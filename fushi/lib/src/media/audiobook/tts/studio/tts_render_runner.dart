/// 有声书制作流程（[TtsRenderRunner] 的 app 实现）。
///
/// 规划 → 按章逐句合成 → 按章编码 m4a → （可选）语音识别校对 → 作为普通有声书
/// 入库。
///
/// - 计划一律走 [buildStudioPlan]：校对结果与「单句重新生成」按计划下标指认句子，
///   与制作台同一口径。
/// - 多声优配音：每句的声音按选角表（`ttsCastStoreFor`）取，没分配的用任务默认
///   声音；缓存键按各句自己的声音算，所以章清单里的键序已含声音——给某个角色换
///   声音只让含它台词的章失效，章里没变的句子直接取现有的帧（`tts_chapter_build.dart`）。
/// - 逐句音频在 TTS 缓存里，缓存上限 512 MB，整本书可能超过：只在一章合成到编码
///   完成之间 pin 住这一章的键，绝不 pin 整本书。
/// - 已编码的章落在任务工作目录（`<tts_render>/<job.id>/tts_sNNNN.m4a`，按 spine
///   下标命名，+ 同名 `.json` 记录按序键与每句时长），重跑时键序一致的章直接跳过合成
///   与编码。
/// - 入库是合并（`tts_chapter_set.dart`）：本次做的章换掉同一章的旧成品，这本书已有的
///   其它制作出来的章原样保留，整组按 spine 顺序排；现有有声书是导入的时整组替换。
/// - 某句合成失败（重试用尽）不让整章失败：成品里放占位静音、记进这本书的未配音
///   账本（`tts_render_unvoiced.dart`），任务结果带上句数与来由，之后在制作台补回。
///   某个声音的引擎不可用（这个声音连续失败熔断，按声音分别计数）才让任务失败。
/// - 系列：选角表叠在系列声音指派上解析（`tts_series_cast.dart`）。
/// - 演出稿（设计 §8）：每句按选角表的种子合成（单句写下的 → 作品默认；只对声明支持
///   种子的引擎生效，缓存键只含生效的字段）；跑过选角标注的章按「转场基础值 + 一拍」
///   插句间停顿（`tts_cast_timing.dart`，与漫画共用转场判定）。
/// - 入库时每章的清单也存进持久目录（`<stem>.tts-chapter.json`）：之后的新任务里键序
///   没变的章直接沿用已入库的成品（按章认，与这次选了哪几章无关），只重编受影响的章
///   （补回、换某个角色的声音时）。各句的逐字时间也在清单里：引擎给了词 / 字边界的在合成时
///   存下，没给的在语音识别校对时顺便补（全屏歌词动画、跨页翻页按它走）。清单是「这本
///   有声书有哪几章」的唯一记录。
/// - 工作目录保留到入库成功，成功后删除；失败 / 取消的任务目录归队列管（被同一本书
///   的新任务取代或被移除时删，启动时清孤儿，见 [TtsRenderQueue]）。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:fushi_asr_core/asr_core.dart'
    show
        AsrAccelerationPreference,
        AsrCueTokenTiming,
        AsrLanguage,
        AsrRunningTranscription,
        AsrTranscribeEvent,
        AsrTranscribeFinishedEvent,
        AsrTranscribePausedEvent,
        AsrTranscribePlan,
        AsrTranscribeProgressEvent,
        AsrTranscribeResult,
        AsrTranscriptionService,
        FfmpegAsrPcmSource;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart'
    show resolveFfmpegBackend;
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/tts_silence.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/render/tts_pause.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/render/tts_unvoiced.dart';
import 'package:fushi_engine/tts/tts_audio_cache.dart';
import 'package:fushi_engine/tts/tts_direction.dart';
import 'package:fushi_engine/tts/tts_pronunciation.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_retry.dart';
import 'package:fushi_engine/tts/tts_token_timing.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:fushi_engine/tts/local/irodori_voice_pack_provider.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/asr_host/asr_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_build.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_segments.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_set.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_chapter_sort.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_encode.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_keying.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_unvoiced.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_verify.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_tail_check.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_voices.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_cast.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi/src/media/audiobook/tts/irodori_voice_packs.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_render_service.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 工作目录里「重新生成的缓存已丢弃」的标记：续跑同一任务时不再丢第二次（否则会把
/// 已经重新合成好的音频又删掉）。
const String _kRegeneratedMarker = 'regenerated.done';

/// 合成一句要用的引擎实例；[group] = 预设 id，同组共用一个并发上限；[gap] = 每个
/// 实际发出的请求之后再等多久（在线声音的「每句间隔」）。
typedef _SentenceVoice = ({
  TtsProvider provider,
  int maxConcurrency,
  Duration gap,
  String group,
});

/// 一份声音在这次制作里的并发与每句间隔。任务的限流参数（「同时请求数」「每句间隔」）
/// 只作用于在线引擎；本机 / 系统声音照声音预设自己的并发、不加间隔。
({int concurrency, Duration gap}) ttsRenderVoicePacing(
  TtsRenderJob job,
  TtsProviderDescriptor descriptor,
  TtsVoicePreset preset,
) {
  final int base = ttsEffectiveConcurrency(descriptor, preset);
  if (descriptor.category != TtsProviderCategory.online) {
    return (concurrency: base, gap: Duration.zero);
  }
  return (
    concurrency: (job.onlineConcurrency ?? base).clamp(1, kTtsMaxConcurrency),
    gap: Duration(milliseconds: job.sentenceGapMs),
  );
}

/// 这次制作的重试策略：429 怎么处理由任务的「被限流时」决定
/// （[TtsRateLimitAction]），其余临时失败照默认退避。
TtsRetryPolicy ttsRenderRetryPolicy(TtsRenderJob job) =>
    switch (job.rateLimitAction) {
      TtsRateLimitAction.waitRetry => TtsRetryPolicy.patientRateLimit,
      TtsRateLimitAction.pause => TtsRetryPolicy.pauseOnRateLimit,
    };

/// 合成失败 → 任务失败码。选了「被限流时暂停」的 429 记成 `rate_limited_paused`
/// （界面提示稍后重试会接着做），其余 `tts_<码>`。
String ttsRenderFailureCodeFor(TtsRenderJob job, TtsFailure failure) =>
    failure.code == TtsFailureCode.rateLimited &&
        job.rateLimitAction == TtsRateLimitAction.pause
    ? 'rate_limited_paused'
    : 'tts_${failure.code.name}';

/// 合成失败 → 任务失败（码见 [ttsRenderFailureCodeFor]）。参数不被支持时 detail 只放
/// 服务端指认的参数名（白名单 ASCII），没指认就留空：界面按它拼「不支持某参数」、决定
/// 给不给「关闭语气指令」（`ttsPresetsNeedingDeliveryOff`），不能把 `HTTP 400` 这类
/// 诊断当成参数名。
TtsRenderFailure ttsRenderFailureFor(TtsRenderJob job, TtsFailure failure) =>
    TtsRenderFailure(
      ttsRenderFailureCodeFor(job, failure),
      failure.code == TtsFailureCode.unsupportedParameter
          ? failure.param
          : failure.detail,
    );

class AppTtsRenderRunner implements TtsRenderRunner {
  AppTtsRenderRunner({required this.appModel});

  final AudioProductionHost appModel;

  @override
  Future<({bool verified, List<TtsRenderFlag> flags})> run(
    TtsRenderJob job, {
    required TtsRenderProgress onProgress,
    required TtsRenderCancelToken cancel,
  }) async {
    // 漫画卷：演出稿 → 每句一段音频 + 成品清单（另一条流程，见
    // `manga_audio_render_service.dart`）。
    if (job.kind == TtsRenderJobKind.manga) {
      return runMangaRenderJob(
        appModel,
        job,
        onProgress: onProgress,
        cancel: cancel,
      );
    }
    onProgress(TtsRenderJobPhase.planning, 0, 0);
    final TtsServices tts = TtsServices.of(appModel.prefsRepo);
    final ({EpubBookRow row, EpubBook book})? loaded = await loadEpubForStudio(
      appModel.database,
      job.bookKey,
    );
    if (loaded == null) throw const TtsRenderFailure('book_missing');
    // 独立字幕书由字幕生成的正文不能另配有声书：合成前就拒，不白跑整本再在落库时被拒。
    try {
      await AudiobookRepository(appModel.database).requireBodyBook(job.bookKey);
    } on AudiobookOnGeneratedBodyException {
      throw const TtsRenderFailure('generated_body');
    }
    // 选角表 + 系列档案先读：系列用词替换表要改写这次实际念的文字与 cue 文本（文字
    // 变了缓存键 / 章清单键跟着变，受影响的章自然重做）。
    final TtsCastBundle bundle = await loadTtsCastBundle(appModel, job.bookKey);
    final TtsBookPlan plan = ttsPlanWithSubstitutions(
      await buildStudioPlan(loaded.book, tts),
      (await SettingMap.load()).renderingTable(
        bundle.series?.substitutions ?? const <CastTextSubstitution>[],
      ),
      cast: bundle.cast,
      roster: bundle.series?.roster ?? kTtsNoSeriesRoster,
    );
    final List<TtsRenderChapter> chapters = groupTtsRenderChapters(
      plan.sentences,
      sections: job.sections.toSet(),
    );
    if (chapters.isEmpty) throw const TtsRenderFailure('empty_book');

    // 每句的声音：单句指定 → 角色（本书 → 系列）→ 任务默认声音。用到的每份预设各
    // 解析一次。任务默认声音不可用如实失败；角色 / 单句的声音缺失 / 不可用 / 不完整
    // 时，那些句子占位记账（不悄悄换成别的声音），其余照常生成。引擎实例先建：每句
    // 实际下发的演出参数（种子）取决于引擎声明的能力，缓存键要跟着它算。
    final TtsCast cast = bundle.cast;
    final CastVoicingStore voicingStore = ttsVoicingStoreFor(appModel);
    final TtsRenderKeying keying = await TtsRenderKeying.open(
      tts: tts,
      // 声音预设 + 声音包（`pack:<packId>/<group>`）：选角表里两类 id 都可能出现。
      presets: ttsProductionPresets(tts, appModel),
      sentences: plan.sentences,
      indices: <int>[
        for (final TtsRenderChapter c in chapters) ...c.planIndices,
      ],
      cast: cast,
      defaultPresetId: job.presetId,
    );
    try {
      cancel.throwIfCancelled();
      return await _runWithProviders(
        job: job,
        loaded: loaded,
        plan: plan,
        chapters: chapters,
        cast: cast,
        voicingStore: voicingStore,
        keying: keying,
        tts: tts,
        onProgress: onProgress,
        cancel: cancel,
      );
    } finally {
      await keying.disposeProviders();
    }
  }

  /// 引擎实例建好之后的整段流程（调用方兜底释放 [keying] 的引擎；合成一结束这里
  /// 就先释放）。
  Future<({bool verified, List<TtsRenderFlag> flags})> _runWithProviders({
    required TtsRenderJob job,
    required ({EpubBookRow row, EpubBook book}) loaded,
    required TtsBookPlan plan,
    required List<TtsRenderChapter> chapters,
    required TtsCast cast,
    required CastVoicingStore voicingStore,
    required TtsRenderKeying keying,
    required TtsServices tts,
    required TtsRenderProgress onProgress,
    required TtsRenderCancelToken cancel,
  }) async {
    final Map<int, String> presetOf = keying.presetOf;
    final Map<String, TtsRenderVoice> voices = keying.voices;
    final Map<String, TtsProvider> providers = keying.providers;
    final String Function(int planIndex) textOf = keying.textOf;
    final String Function(int planIndex) keyOf = keying.keyOf;

    // 只取路径不建目录：渲染可能跑好几个小时，书的有声书行要到入库才落库，空的持久目录
    // 先建出来会被对账当成未登记的孤儿收走（BUG-5825 复审）；入库（[_import]）时才建。
    final Directory persistDir = await AudiobookStorage.persistDirOf(
      job.bookKey,
    );
    final TtsAudioCache cache = await tts.cache();
    final Directory workDir = ttsRenderJobWorkDir(
      ttsRenderWorkRoot(appModel),
      job.id,
    );
    await workDir.create(recursive: true);
    await _dropRegenerated(job, presetOf, keyOf, cache, workDir);

    final TtsCancelToken ttsCancel = TtsCancelToken();
    cancel.onCancel(ttsCancel.cancel);
    // 响度归一化：本机 ffmpeg 量不了响度时如实记下跳过，不算失败。
    final bool loudnorm =
        job.normalizeLoudness &&
        await ttsFfmpegCanMeasureLoudness(resolveFfmpegBackend());
    job.loudnessSkipped = job.normalizeLoudness && !loudnorm;

    final ({List<TtsRenderedChapter> chapters, List<TtsUnvoicedLine> unvoiced})
    rendered = await _renderChapters(
      job: job,
      plan: plan,
      cast: cast,
      chapters: chapters,
      keyOf: keyOf,
      textOf: textOf,
      directionOf: keying.directionOf,
      presetIdOf: (int planIndex) => presetOf[planIndex]!,
      voiceKeyOf: keying.voiceKeyOf,
      unavailableOf: (int planIndex) => keying.unavailable[presetOf[planIndex]],
      persistDir: persistDir,
      voiceOf: (int planIndex) {
        final String presetId = presetOf[planIndex]!;
        if (!voices.containsKey(presetId)) return null;
        final ({int concurrency, Duration gap}) pacing = ttsRenderVoicePacing(
          job,
          voices[presetId]!.descriptor,
          voices[presetId]!.preset,
        );
        return (
          provider: providers[presetId]!,
          maxConcurrency: pacing.concurrency,
          gap: pacing.gap,
          group: presetId,
        );
      },
      cache: cache,
      workDir: workDir,
      loudnorm: loudnorm,
      onProgress: onProgress,
      cancel: cancel,
      ttsCancel: ttsCancel,
    );
    // 合成结束：本地引擎（Irodori 等）别占着显存 / 进程跑后面的语音识别校对。
    await keying.disposeProviders();
    final List<List<AudioCue>> chapterCues = <List<AudioCue>>[
      for (final TtsRenderedChapter c in rendered.chapters) c.cues,
    ];

    final ({bool verified, List<TtsRenderFlag> flags}) check = await _verify(
      job: job,
      row: loaded.row,
      plan: plan,
      chapters: chapters,
      chapterCues: chapterCues,
      // 占位句与纯标点句都是静音，不拿去和识别结果对。
      placeholders: <int>{
        for (final TtsUnvoicedLine line in rendered.unvoiced) line.planIndex,
        for (final TtsRenderChapter chapter in chapters)
          for (final int i in chapter.planIndices)
            if (ttsTextIsSilent(textOf(i))) i,
      },
      workDir: workDir,
      onProgress: onProgress,
      cancel: cancel,
    );
    cancel.throwIfCancelled();

    onProgress(TtsRenderJobPhase.importing, 0, 1);
    await _import(
      job: job,
      rendered: ttsRenderedWithVerification(
        rendered.chapters,
        verified: check.verified,
        flags: check.flags,
      ),
      workDir: workDir,
    );
    // 账本在入库成功后才按最新盘上状态串行对账落盘：入库失败时旧成品还在，且不覆盖
    // 渲染期间并发补回写进去的变更（BUG-6321）。
    final Set<String> renderedLineIds = <String>{
      for (final TtsRenderChapter c in chapters)
        for (final int i in c.planIndices) ttsSentenceLineId(plan.sentences[i]),
    };
    final Set<String> liveLineIds = <String>{
      for (final TtsPlanSentence s in plan.sentences) ttsSentenceLineId(s),
    };
    await voicingStore.update(
      job.bookKey,
      (CastVoicingLedger fresh) => reconcileTtsVoicingLedger(
        ledger: fresh,
        renderedLineIds: renderedLineIds,
        liveLineIds: liveLineIds,
        failures: rendered.unvoiced,
      ),
    );
    job
      ..unvoiced = rendered.unvoiced.length
      ..unvoicedCauses = _unvoicedCauses(rendered.unvoiced);
    onProgress(TtsRenderJobPhase.importing, 1, 1);

    try {
      await workDir.delete(recursive: true);
    } on FileSystemException catch (e, stack) {
      // 有声书已经入库；工作目录删不掉（Windows 上被占用）只占盘，下次同 id 不会
      // 再出现，留日志供排查。
      ErrorLogService.instance.log('TtsRender.cleanup', e, stack);
    }
    return check;
  }

  static List<TtsUnvoicedCause> _unvoicedCauses(List<TtsUnvoicedLine> lines) =>
      ttsUnvoicedCauses(<({String? voice, String code})>[
        for (final TtsUnvoicedLine line in lines)
          (voice: line.voice, code: line.code),
      ]);

  /// 「重新生成」：开始前丢掉这些句的缓存音频（按各句自己的声音算键；不在本次渲染
  /// 范围内的句不处理——丢了也不会被重新合成）。被朗读会话 pin 住的删不掉，如实
  /// 失败（静默跳过等于没重新生成，用户却以为换过了）。
  Future<void> _dropRegenerated(
    TtsRenderJob job,
    Map<int, String> presetOf,
    String Function(int planIndex) keyOf,
    TtsAudioCache cache,
    Directory workDir,
  ) async {
    if (job.regenerate.isEmpty) return;
    final File marker = File(p.join(workDir.path, _kRegeneratedMarker));
    if (await marker.exists()) return;
    for (final int index in job.regenerate) {
      if (!presetOf.containsKey(index)) continue;
      if (!await cache.remove(keyOf(index))) {
        throw const TtsRenderFailure('cache_busy');
      }
    }
    await marker.writeAsString('', flush: true);
  }

  Future<({List<TtsRenderedChapter> chapters, List<TtsUnvoicedLine> unvoiced})>
  _renderChapters({
    required TtsRenderJob job,
    required TtsBookPlan plan,
    required TtsCast cast,
    required List<TtsRenderChapter> chapters,
    required String Function(int planIndex) keyOf,
    required String Function(int planIndex) textOf,
    required TtsDirection Function(int planIndex) directionOf,
    required String Function(int planIndex) presetIdOf,
    required String Function(int planIndex) voiceKeyOf,
    required TtsRenderFailure? Function(int planIndex) unavailableOf,
    required _SentenceVoice? Function(int planIndex) voiceOf,
    required Directory persistDir,
    required TtsAudioCache cache,
    required Directory workDir,
    required bool loudnorm,
    required TtsRenderProgress onProgress,
    required TtsRenderCancelToken cancel,
    required TtsCancelToken ttsCancel,
  }) async {
    final TtsRenderGate gate = TtsRenderGate(kTtsRenderMaxParallel);
    final TtsPausePreset pause = TtsPausePreset.parse(job.pausePreset);
    int totalSentences = 0;
    for (final TtsRenderChapter c in chapters) {
      totalSentences += c.planIndices.length;
    }
    int done = 0;
    final List<TtsRenderedChapter> rendered = <TtsRenderedChapter>[];
    final List<TtsUnvoicedLine> unvoiced = <TtsUnvoicedLine>[];
    // 这次重编的章里配上了几句（本任务或缓存里的真音频；整章沿用的不算）。
    int voicedLines = 0;
    final TtsVoiceBreaker breaker = TtsVoiceBreaker();
    final Set<int> regenerate = job.regenerate.toSet();
    // 已编好的章按 spine 下标认（清单里的 section），与它在哪次任务里排第几无关：
    // 先只做第 2、3 章、再做全书时，2、3 两章直接沿用。
    final Map<int, TtsStoredChapter> workSet = ttsStoredChaptersBySection(
      readTtsStoredChapters(workDir, manifestSuffix: kTtsWorkManifestSuffix),
    );
    final Map<int, TtsStoredChapter> persistedSet = ttsStoredChaptersBySection(
      readTtsLibraryChapters(
        await AudiobookRepository(
          appModel.database,
        ).registrationForBook(job.bookKey),
        persistDir: persistDir,
      ),
    );
    final TtsChapterBuilder builder =
        TtsChapterBuilder(
          backend: resolveFfmpegBackend(),
          workDir: workDir,
          normalize: loudnorm,
          cancel: cancel,
        )..learnGains(<TtsChapterManifest>[
          for (final TtsStoredChapter c in workSet.values) c.manifest,
          for (final TtsStoredChapter c in persistedSet.values) c.manifest,
        ]);
    for (final TtsRenderChapter chapter in chapters) {
      cancel.throwIfCancelled();
      final TtsChapterExpectation expected = ttsChapterExpectation(
        sentences: plan.sentences,
        chapter: chapter,
        keyOf: keyOf,
        pause: pause,
        cast: cast,
      );
      final List<String> keys = expected.keys;
      final List<int> gaps = expected.gapsMs;
      final String outputPath = p.join(workDir.path, '${chapter.stem}.m4a');
      // 本任务已编过这章（续跑）就用它；否则键序没变（且没被要求重新生成）就沿用
      // 已入库的成品。
      final TtsStoredChapter? reuse = findTtsReusableChapter(
        section: chapter.section,
        work: workSet,
        persisted: persistedSet,
        upToDate: (TtsChapterManifest m) => ttsChapterUpToDate(
          m,
          chapter: chapter,
          expected: expected,
          pause: pause,
          loudnorm: loudnorm,
        ),
        regenerate: chapter.planIndices.any(regenerate.contains),
      );
      if (reuse != null) await adoptTtsStoredChapter(reuse, workDir);
      final TtsChapterManifest manifest;
      // 这章各句的逐字时间，取自合成缓存里引擎给的边界。
      List<CueTokenTiming?> timingsOf(
        TtsCachedAudio? Function(String key) audioOf,
        List<int> durations, {
        Map<String, CueTokenTiming> kept = const <String, CueTokenTiming>{},
      }) => <CueTokenTiming?>[
        for (int k = 0; k < keys.length; k++)
          if (audioOf(keys[k]) case final TtsCachedAudio audio)
            ttsCueTokenTiming(
              text: plan.sentences[chapter.planIndices[k]].text,
              spokenText: textOf(chapter.planIndices[k]),
              boundaries: audio.boundaries,
              durationMs: durations[k],
            )
          else
            kept[keys[k]],
      ];
      if (reuse != null) {
        if (reuse.manifest.timings != null) {
          manifest = reuse.manifest;
        } else {
          // 以前做的章没存逐字时间：逐句音频还在缓存里就补上，不用重新合成。
          final Map<String, TtsCachedAudio> cached = <String, TtsCachedAudio>{
            for (final String key in keys.toSet())
              if (await cache.lookup(key) case final TtsCachedAudio audio)
                key: audio,
          };
          manifest = reuse.manifest.withTimings(
            timingsOf((String key) => cached[key], reuse.manifest.durationsMs),
          );
        }
        done += keys.length;
        onProgress(TtsRenderJobPhase.synthesizing, done, totalSentences);
      } else {
        void logFailure(String summary) => ErrorLogService.instance.log(
          'TtsRender.encode(${job.bookKey}#${chapter.section})',
          summary,
          StackTrace.current,
        );
        final List<String> texts = <String>[
          for (final int i in chapter.planIndices) textOf(i),
        ];
        // 键 → 本章第一次出现在第几句。
        final Map<String, int> firstOf = <String, int>{};
        for (int k = 0; k < keys.length; k++) {
          if (!ttsTextIsSilent(texts[k])) firstOf.putIfAbsent(keys[k], () => k);
        }
        // 没变的句子从现有成品里取帧，只有剩下的才合成。
        final TtsChapterBuild build = await builder.open(
          section: chapter.section,
          keys: firstOf.keys.toSet(),
          work: workSet[chapter.section],
          persisted: persistedSet[chapter.section],
          regenerate: <String>{
            for (int k = 0; k < keys.length; k++)
              if (regenerate.contains(chapter.planIndices[k])) keys[k],
          },
          opus: job.opus,
          onFailure: logFailure,
        );
        // 旧章没有句段：缓存里还有原音频的照常走合成（直接命中），没有的从旧章里切。
        final Set<String> cut = <String>{
          for (final String key in build.legacyKeys)
            if (await cache.lookup(key) == null) key,
        };
        bool kept(String key) => build.has(key) || cut.contains(key);
        final List<int> pending = <int>[
          for (int k = 0; k < keys.length; k++)
            if (!kept(keys[k])) k,
        ];
        final List<String> pinned = <String>[
          for (final int k in pending) keys[k],
        ];
        // 先 pin 再合成：obtain 发布新文件时会顺手淘汰，未 pin 的同章旧句可能被挤掉。
        for (final String key in pinned) {
          cache.pin(key);
        }
        try {
          final int reused = keys.length - pending.length;
          done += reused;
          voicedLines += reused;
          onProgress(TtsRenderJobPhase.synthesizing, done, totalSentences);
          await build.cutLegacy(cut);
          final ({
            Map<String, TtsCachedAudio> audio,
            Map<String, Object> failures,
            Set<String> silent,
          })
          synth = await _synthesizeChapter(
            job: job,
            planIndices: <int>[
              for (final int k in pending) chapter.planIndices[k],
            ],
            keys: pinned,
            textOf: textOf,
            directionOf: directionOf,
            cache: cache,
            voiceOf: voiceOf,
            unavailableOf: unavailableOf,
            breaker: breaker,
            gate: gate,
            cancel: cancel,
            ttsCancel: ttsCancel,
            onSentencesDone: (int count) {
              done += count;
              onProgress(TtsRenderJobPhase.synthesizing, done, totalSentences);
            },
          );
          // 没配上的句：成品里占位静音，记下来交给账本。纯标点句同样放一段静音，
          // 但不进账本、章清单里记真键（它没有要念的内容，不算失败）。
          final List<bool> placeholder = ttsChapterPlaceholderMask(
            keys: keys,
            failures: synth.failures.keys.toSet(),
            silent: synth.silent,
          );
          voicedLines += synth.audio.length;
          for (int k = 0; k < keys.length; k++) {
            if (!synth.failures.containsKey(keys[k])) continue;
            final int planIndex = chapter.planIndices[k];
            final Object error = synth.failures[keys[k]]!;
            unvoiced.add(
              TtsUnvoicedLine(
                planIndex: planIndex,
                lineId: ttsSentenceLineId(plan.sentences[planIndex]),
                text: texts[k],
                voice: presetIdOf(planIndex),
                code: ttsUnvoicedCode(error),
                detail: ttsUnvoicedDetail(error),
              ),
            );
          }
          onProgress(
            TtsRenderJobPhase.encoding,
            chapter.fileIndex,
            chapters.length,
          );
          await build.encodeVoiced(
            <String, ({String path, int durationMs})>{
              for (final MapEntry<String, TtsCachedAudio> e
                  in synth.audio.entries)
                e.key: (path: e.value.path, durationMs: e.value.durationMs),
            },
            voiceOf: (String key) =>
                voiceKeyOf(chapter.planIndices[firstOf[key]!]),
          );
          final ({List<int> durationsMs, TtsChapterSegments layout}) built =
              await build.assemble(
                outputPath: outputPath,
                lines: <({String key, int? silenceMs})>[
                  for (int k = 0; k < keys.length; k++)
                    (
                      key: keys[k],
                      silenceMs: placeholder[k]
                          ? estimatePlaceholderMs(texts[k])
                          : null,
                    ),
                ],
                gapsMs: gaps,
              );
          manifest =
              TtsChapterManifest(
                opus: build.codec == TtsChapterCodec.opus,
                section: chapter.section,
                keys: ttsChapterManifestKeys(
                  keys: keys,
                  failures: synth.failures.keys.toSet(),
                ),
                durationsMs: built.durationsMs,
                pausePreset: pause.name,
                loudnorm: loudnorm,
                gapsMs: gaps,
                presetId: job.presetId,
                segments: built.layout,
              ).withTimings(
                timingsOf(
                  (String key) => synth.audio[key],
                  built.durationsMs,
                  kept: build.timings,
                ),
              );
          await File(
            p.join(workDir.path, '${chapter.stem}$kTtsWorkManifestSuffix'),
          ).writeAsString(manifest.encode(), flush: true);
          await build.discardSegments();
        } finally {
          for (final String key in pinned) {
            cache.unpin(key);
          }
        }
      }
      onProgress(
        TtsRenderJobPhase.encoding,
        chapter.fileIndex + 1,
        chapters.length,
      );
      rendered.add(
        TtsRenderedChapter(
          section: chapter.section,
          audioPath: outputPath,
          manifest: manifest,
          cues: buildTtsChapterCues(
            bookKey: job.bookKey,
            sentences: plan.sentences,
            chapter: chapter,
            durationsMs: manifest.durationsMs,
            gapsMs: gaps,
            segments: manifest.segments,
            timings: manifest.timings,
          ),
          fileDurationMs:
              manifest.segments?.fileDurationMs ??
              ttsChapterFileDurationMs(manifest.durationsMs, gaps),
        ),
      );
    }
    // 要重编的句子一句都没配上：入库只会拿静音换掉旧章，不论几句都停下（与漫画整卷
    // 同一判据）。
    if (ttsNothingVoiced(failed: unvoiced.length, voiced: voicedLines)) {
      throw TtsRenderStopped(
        kTtsMostlyUnvoicedCode,
        causes: _unvoicedCauses(unvoiced),
      );
    }
    return (chapters: rendered, unvoiced: unvoiced);
  }

  /// 合成一章里还没有声音的句子（[keys] 与 [planIndices] 一一对应，同键只合成一次）。每种声音各自一个工作池、不超过它引擎的并发上限，
  /// 所有声音共用一道总闸 [gate]。
  ///
  /// 一句在重试用尽后仍失败（[ttsFailureIsPerLine]）或声音解析不到：记进返回的
  /// `failures`（键 → 失败），其余句子照常合成。熔断（[breaker]）、取消或其它异常：
  /// 停止派发新句、取消同章在途请求，抛第一个失败。
  ///
  /// 纯标点 / 符号句（[ttsTextIsSilent]，如「！」）不送引擎：记进返回的 `silent`，
  /// 由调用方放一段停顿。
  Future<
    ({
      Map<String, TtsCachedAudio> audio,
      Map<String, Object> failures,
      Set<String> silent,
    })
  >
  _synthesizeChapter({
    required TtsRenderJob job,
    required List<int> planIndices,
    required List<String> keys,
    required String Function(int planIndex) textOf,
    required TtsDirection Function(int planIndex) directionOf,
    required TtsAudioCache cache,
    required _SentenceVoice? Function(int planIndex) voiceOf,
    required TtsRenderFailure? Function(int planIndex) unavailableOf,
    required TtsVoiceBreaker breaker,
    required TtsRenderGate gate,
    required TtsRenderCancelToken cancel,
    required TtsCancelToken ttsCancel,
    required void Function(int count) onSentencesDone,
  }) async {
    final TtsChapterSorting<_SentenceVoice> sorted = sortTtsChapterSentences(
      keys: keys,
      planIndices: planIndices,
      textOf: textOf,
      directionOf: directionOf,
      voiceOf: voiceOf,
      unavailableOf: (int planIndex) => unavailableOf(planIndex)!,
    );
    final LinkedHashMap<String, TtsChapterSentence<_SentenceVoice>> byKey =
        sorted.byKey;
    final Map<String, int> occurrences = sorted.occurrences;
    final Map<String, Object> failures = sorted.failures;
    final Set<String> silent = sorted.silent;
    // 纯标点句与声音解析不到的句子不进合成池，直接算处理完（停顿 / 占位）。
    for (final String key in <String>{...silent, ...failures.keys}) {
      onSentencesDone(occurrences[key]!);
    }
    // 按声音分组（同一份预设 = 同一个引擎实例 = 同一个并发上限）。
    final Map<String, List<String>> keysByVoice = <String, List<String>>{};
    byKey.forEach((String key, TtsChapterSentence<_SentenceVoice> item) {
      keysByVoice.putIfAbsent(item.voice.group, () => <String>[]).add(key);
    });
    final Map<String, TtsCachedAudio> results = <String, TtsCachedAudio>{};
    final TtsCancelToken chapterCancel = TtsCancelToken();
    final void Function() unlink = ttsCancel.onCancel(chapterCancel.cancel);
    Object? firstError;
    StackTrace? firstStack;

    final TtsRetryPolicy retryPolicy = ttsRenderRetryPolicy(job);

    Future<void> pool(List<String> voiceKeys) async {
      final _SentenceVoice voice = byKey[voiceKeys.first]!.voice;
      int next = 0;
      // 同一份声音被限流后的冷却截止时刻：一路拿到 429，同池其它路在发下一个请求前
      // 也等到这里（按服务端 Retry-After / 退避算出），不在冷却期里继续打服务端。
      DateTime? cooldownUntil;
      IrodoriRenderLine lineFor(String key) {
        final TtsChapterSentence<_SentenceVoice> item = byKey[key]!;
        return (
          key: key,
          provider: item.voice.provider,
          text: item.text,
          direction: item.direction,
        );
      }

      Future<void> worker() async {
        final IrodoriRenderWindow window = IrodoriRenderWindow(cache);
        try {
          bool pendingGap = false;
          while (firstError == null && !chapterCancel.isCancelled) {
            if (next >= voiceKeys.length) return;
            // 每句间隔：上一个请求真的发出去了（不是命中缓存）才等。
            if (pendingGap) {
              pendingGap = false;
              try {
                await ttsCancellableDelay(voice.gap, chapterCancel);
              } on TtsFailure {
                return;
              }
            }
            final DateTime? until = cooldownUntil;
            if (until != null) {
              final Duration wait = until.difference(DateTime.now());
              if (wait > Duration.zero) {
                try {
                  await ttsCancellableDelay(wait, chapterCancel);
                } on TtsFailure {
                  return;
                }
              }
            }
            if (firstError != null || chapterCancel.isCancelled) return;
            if (next >= voiceKeys.length) return;
            final String key = voiceKeys[next++];
            await gate.acquire();
            try {
              if (firstError != null || chapterCancel.isCancelled) return;
              // 在线引擎的临时失败（断连 / 超时 / 429 / 5xx）先有限次退避重试，
              // 与朗读调度共用 ttsWithRetry；429 的处理按任务的「被限流时」
              // （[ttsRenderRetryPolicy]）。用尽仍失败才判整章失败。
              results[key] = await ttsWithRetry(
                () => cache.obtain(key, (String outputPath) {
                  pendingGap = voice.gap > Duration.zero;
                  return window.synthesize(
                    lineFor(key),
                    outputPath: outputPath,
                    cancel: chapterCancel,
                    following: () => voiceKeys.skip(next).map(lineFor),
                  );
                }),
                cancel: chapterCancel,
                policy: retryPolicy,
                onRetry: (int retry, TtsFailure failure, Duration delay) {
                  if (failure.code != TtsFailureCode.rateLimited) return;
                  final DateTime end = DateTime.now().add(delay);
                  final DateTime? current = cooldownUntil;
                  if (current == null || end.isAfter(current)) {
                    cooldownUntil = end;
                  }
                },
              );
              breaker.recordSuccess(voice.group);
              onSentencesDone(occurrences[key]!);
            } catch (e, stack) {
              // 这一句没配上：占位记账，接着做别的句子；连续失败到熔断线才判
              // 引擎不可用、整章失败。
              if (!chapterCancel.isCancelled &&
                  ttsFailureIsPerLine(e) &&
                  !breaker.recordFailure(voice.group)) {
                failures[key] = e;
                onSentencesDone(occurrences[key]!);
                continue;
              }
              if (firstError == null) {
                firstError = e;
                firstStack = stack;
                chapterCancel.cancel();
              }
              return;
            } finally {
              gate.release();
            }
          }
        } finally {
          await window.close();
        }
      }

      final int workers = voice.maxConcurrency.clamp(1, voiceKeys.length);
      await Future.wait(<Future<void>>[
        for (int i = 0; i < workers; i++) worker(),
      ]);
    }

    try {
      await Future.wait(<Future<void>>[
        for (final List<String> voiceKeys in keysByVoice.values)
          pool(voiceKeys),
      ]);
    } finally {
      unlink();
    }
    cancel.throwIfCancelled();
    final Object? error = firstError;
    if (error != null) {
      if (error is TtsFailure) {
        ErrorLogService.instance.log(
          'TtsRender.synth',
          'job=${job.id} code=${error.code.name}'
              '${error.param != null ? ' param=${error.param}' : ''}'
              '${error.detail != null ? ' detail=${error.detail}' : ''}',
          firstStack,
        );
        throw ttsRenderFailureFor(job, error);
      }
      Error.throwWithStackTrace(error, firstStack ?? StackTrace.current);
    }
    return (audio: results, failures: failures, silent: silent);
  }

  /// 语音识别校对。没开、平台不支持、识别模型没下载时跳过（verified = false，
  /// 不替用户下载几百 MB 模型）。
  Future<({bool verified, List<TtsRenderFlag> flags})> _verify({
    required TtsRenderJob job,
    required EpubBookRow row,
    required TtsBookPlan plan,
    required List<TtsRenderChapter> chapters,
    required List<List<AudioCue>> chapterCues,
    required Set<int> placeholders,
    required Directory workDir,
    required TtsRenderProgress onProgress,
    required TtsRenderCancelToken cancel,
  }) async {
    const ({bool verified, List<TtsRenderFlag> flags}) skipped = (
      verified: false,
      flags: <TtsRenderFlag>[],
    );
    if (!job.verify || !isAsrSupported) return skipped;
    const AsrAccelerationPreference preference = AsrAccelerationPreference.auto;
    final AsrLanguage language =
        AsrLanguage.fromBookLanguage(
          await declaredBookContentLanguage(appModel.database, row.bookKey),
        ) ??
        AsrLanguage.fromTag(appModel.prefsRepo.asrTranscribeLanguage) ??
        AsrLanguage.japanese;
    final AsrTranscriptionService service = createAsrTranscriptionService();
    final AsrTranscribePlan asrPlan = await service.plan(
      language: language,
      preference: preference,
    );
    if (!asrPlan.modelReady) return skipped;

    final List<TtsRenderFlag> flags = <TtsRenderFlag>[];
    // 识别后替换：与设置页 / 制作台同一份规则，开始校对时读一次。
    final List<TtsPronunciationRule> heardRewrites = TtsServices.of(
      appModel.prefsRepo,
    ).textRules.load(TtsTextRuleKind.postRecognition);
    onProgress(TtsRenderJobPhase.verifying, 0, chapters.length);
    for (int c = 0; c < chapters.length; c++) {
      cancel.throwIfCancelled();
      final TtsRenderChapter chapter = chapters[c];
      final String audioPath = p.join(workDir.path, '${chapter.stem}.m4a');
      try {
        final String srtPath = await _transcribe(
          service: service,
          audioPath: audioPath,
          language: language,
          plan: asrPlan,
          preference: preference,
          cancel: cancel,
        );
        final List<AudioCue> asrCues = await SrtParser.parse(
          srtFile: File(srtPath),
          bookKey: job.bookKey,
        );
        final List<AsrCueTokenTiming>? timings =
            await AsrTranscriptionService.readCueTokenTimings(
              srtPath,
              expectedCount: asrCues.length,
            );
        final List<TtsHeardToken> heard = ttsHeardTokensFromAsr(
          asrCues,
          timings,
        );
        if (timings != null && timings.length == asrCues.length) {
          attachTtsHeardTimings(chapterCues[c], heard, skip: placeholders);
        }
        final List<TtsVerifySentence> sentences = <TtsVerifySentence>[
          // 占位句是静音，已经记在未配音账本里，不再算校对问题。
          for (final AudioCue cue in chapterCues[c])
            if (!placeholders.contains(cue.sentenceIndex))
              TtsVerifySentence(
                planIndex: cue.sentenceIndex,
                text: plan.sentences[cue.sentenceIndex].text,
                spokenText: plan.sentences[cue.sentenceIndex].spokenText,
                startMs: cue.startMs,
                endMs: cue.endMs,
              ),
        ];
        final Set<int> vocalizations = sentences.isEmpty
            ? <int>{}
            : await ttsVocalizationFlags(
                FfmpegAsrPcmSource(
                  backend: const FushiAsrFfmpegBackend(),
                  parallelism: 1,
                ).decode(audioPath, chunkSeconds: 60),
                sentences,
                checkCancelled: cancel.throwIfCancelled,
              );
        flags.addAll(
          flagTtsChapterSentences(
            sentences: sentences,
            vocalizations: vocalizations,
            heard: heard,
            heardRewrites: heardRewrites,
          ),
        );
        // 识别任务目录只为这次校对存在（断点续跑靠它），用完即删。
        await service.discard(<String>[audioPath], language);
      } on TtsRenderCancelled {
        rethrow;
      } on Exception catch (e, stack) {
        ErrorLogService.instance.log(
          'TtsRender.verify(${job.bookKey}#${chapter.section})',
          e,
          stack,
        );
        throw TtsRenderFailure('verify_failed', e.runtimeType.toString());
      }
      onProgress(TtsRenderJobPhase.verifying, c + 1, chapters.length);
    }
    return (verified: true, flags: flags);
  }

  Future<String> _transcribe({
    required AsrTranscriptionService service,
    required String audioPath,
    required AsrLanguage language,
    required AsrTranscribePlan plan,
    required AsrAccelerationPreference preference,
    required TtsRenderCancelToken cancel,
  }) async {
    final AsrRunningTranscription running = await service.start(
      audioPaths: <String>[audioPath],
      language: language,
      variant: plan.variant,
      preference: preference,
    );
    bool live = true;
    cancel.onCancel(() {
      if (live) running.requestPause();
    });
    AsrTranscribeResult? result;
    try {
      await for (final AsrTranscribeEvent event in running.run()) {
        switch (event) {
          case AsrTranscribeProgressEvent():
            break;
          case AsrTranscribePausedEvent():
            // 只有取消会请求暂停；进度留在识别任务目录，重试从断点接着跑。
            throw const TtsRenderCancelled();
          case AsrTranscribeFinishedEvent(
            result: final AsrTranscribeResult done,
          ):
            result = done;
        }
      }
    } finally {
      live = false;
      await running.dispose();
    }
    final AsrTranscribeResult done =
        result ?? (throw StateError('ASR ended without a result'));
    return done.srtPath;
  }

  /// 入库：停掉这本书的播放，现有有声书与本次做的章合并（[landTtsRenderedChapters]）。
  Future<void> _import({
    required TtsRenderJob job,
    required List<TtsRenderedChapter> rendered,
    required Directory workDir,
  }) async {
    final FushiDatabase db = appModel.database;
    // 渲染期间书被删了：不给不存在的书落一本有声书。
    final EpubBookRow? row = await db.getEpubBook(job.bookKey);
    if (row == null) throw const TtsRenderFailure('book_missing');

    // 先停掉这本书的播放：句柄不放，持久目录里的旧音频删不掉 / 换不掉。
    await appModel.audiobookHost.audiobookSession.stopIfPlayingAny(<String>[
      job.bookKey,
    ]);
    await landTtsRenderedChapters(
      db: db,
      bookKey: job.bookKey,
      title: row.title,
      author: row.author,
      workDir: workDir,
      rendered: rendered,
      replaces: job.replaces,
    );
  }
}
