import 'dart:io';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/media/display_title.dart';
import 'package:fushi/src/media/favorites/favorite_batch_mining_plan.dart';
import 'package:fushi/src/media/favorites/favorite_mining_item.dart';
import 'package:fushi/src/media/nsfw/nsfw_card_image.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/mining/immersion_mining_engine.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/dictionary_webview_media.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/tts_channel.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/mining/immersion_mining_request.dart';
import 'package:path/path.dart' as p;

/// 一条收藏写卡的结果，外加「整批要不要就此停下」。
///
/// [abortBatch] 只在 Anki 未配置时为真：那不是这一条的问题，后面每一条都会同样失败，
/// 批量流程据此只报一次、把剩下的标成跳过，而不是刷一屏同样的错误。
class FavoriteBatchMineOutcome {
  const FavoriteBatchMineOutcome(this.result, {this.abortBatch = false});

  final FavoriteBatchItemResult result;
  final bool abortBatch;
}

/// 成功写入的一条在批量列表里附的那句话：音频缺失原因，加上结果带回的提示
/// （[mineOutcomeNotices]：「保存到」被主机退回默认 BUG-4287、按钮点名的笔记类型这里没有）。
/// 批量制卡不弹逐张的结果提示，这一行就是用户唯一能看到的地方；都没有时 null。
@visibleForTesting
String? favoriteBatchAddedMessage(MineOutcome outcome) {
  final String? audioWarning = outcome.audioWarning;
  final List<String> parts = <String>[
    if (audioWarning != null && audioWarning.isNotEmpty) audioWarning,
    ...mineOutcomeNotices(outcome),
  ];
  return parts.isEmpty ? null : parts.join('\n');
}

/// 收藏夹一键制卡的「媒体 + 落卡」执行层：拿到一条收藏和弹窗产出的词典字段后，
/// 配上句子媒体写进 Anki，并记制卡统计与制卡历史。不碰 UI、不碰 WebView。
///
/// 媒体口径与各宿主的手动制卡一致：
/// - 视频：本地文件走 [ImmersionMiningEngine]（与视频页同一引擎、同一套图片模式 /
///   动图格式 / 压缩档偏好）；
/// - 书 / 有声书 / 歌词：按收藏锚点在有声书 cue 里定位，[TtsChannel.extractAudioSegment]
///   截句子音频（与阅读器同一个裁剪入口、同一压缩档），封面取书的封面；
/// - 其余（游戏、流媒体、没挂有声书、锚点对不上）：纯文字卡，结果里写明原因。
///
/// 同一个 runner 实例在一批里复用：书的 cue / 音频文件 / 视频行按 bookKey 缓存，
/// 一本书收藏了几十句也只查一次库。
class FavoriteBatchMiningRunner {
  FavoriteBatchMiningRunner({
    required this.appModel,
    required this.repo,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final AppModel appModel;
  final BaseAnkiRepository repo;
  final DateTime Function() _now;

  /// 偏好的唯一取用口（本类只经它读偏好）。
  PreferencesRepository get _prefs => appModel.prefsRepo;

  final Map<String, Future<_AudiobookSource?>> _audiobookCache =
      <String, Future<_AudiobookSource?>>{};
  final Map<String, Future<VideoBookRow?>> _videoCache =
      <String, Future<VideoBookRow?>>{};
  final Map<String, Future<EpubBookRow?>> _epubCache =
      <String, Future<EpubBookRow?>>{};

  FushiDatabase get _db => appModel.database;

  /// 写一条卡。[payload] 是 popup.js `fushiPopupBuildMinePayloadFor` 的产物（与手动
  /// 点「+」交给宿主的字段逐字段一致）。永不抛异常：任何意外都折成 failed。
  Future<FavoriteBatchMineOutcome> mine(
    FavoriteMiningItem item,
    Map<String, String> payload,
  ) async {
    try {
      return await _mine(item, payload);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('FavoriteBatchMining.mine', e, stack);
      return FavoriteBatchMineOutcome(
        FavoriteBatchItemResult(
          status: FavoriteBatchItemStatus.failed,
          message: '$e',
        ),
      );
    }
  }

  Future<FavoriteBatchMineOutcome> _mine(
    FavoriteMiningItem item,
    Map<String, String> payload,
  ) async {
    // 外字等词典媒体：repo 落卡时从缓存读字节，必须先落盘（与弹窗 mineEntry 桥同序）。
    await writeDictionaryMediaCache(payload['dictionaryMedia'] ?? '');
    final Map<String, String> fields = Map<String, String>.of(payload)
      ..remove('entryIndex');
    final FavoriteMiningMediaPlan plan = await planFor(item);
    return switch (plan) {
      FavoriteVideoClipPlan() => _mineVideo(item, fields, plan),
      FavoriteAudioClipPlan() => _mineWithAudio(item, fields, plan),
      FavoriteTextOnlyPlan(:final FavoriteTextOnlyReason reason) =>
        _mineWithContext(
          item,
          fields,
          await _textContext(item),
          // 挂了有声书却没取到这句的原声：不拿朗读声音顶替。
          originalAudioMissed:
              reason == FavoriteTextOnlyReason.audioRangeUnresolved ||
              reason == FavoriteTextOnlyReason.audioFileMissing,
          textOnlyReason: reason,
        ),
    };
  }

  /// 这一条该配什么媒体（查库 + 纯决策层）。公开给页面预览用。
  Future<FavoriteMiningMediaPlan> planFor(FavoriteMiningItem item) async {
    final String? bookKey = item.bookKey;
    if (item.isVideo) {
      if (bookKey == null || bookKey.isEmpty) {
        return const FavoriteTextOnlyPlan(FavoriteTextOnlyReason.videoMissing);
      }
      final VideoBookRow? row = await _videoRow(bookKey);
      final FavoriteMiningMediaPlan plan = planVideoFavoriteMedia(
        item: item,
        videoTitle: row?.title,
        videoPath: rootRegistry.tryResolveNullable(row?.videoPath),
        playlistJson: row?.playlistJson,
      );
      if (plan is FavoriteVideoClipPlan && !File(plan.filePath).existsSync()) {
        return const FavoriteTextOnlyPlan(FavoriteTextOnlyReason.videoMissing);
      }
      return plan;
    }
    // 网页视频（KGC1ifR1a3）：媒体在浏览器里，App 拿不到可截的文件 → 纯文字卡。
    if (item.source == kFavoriteSentenceSourceGame ||
        item.source == kFavoriteSentenceSourceWeb ||
        bookKey == null ||
        bookKey.isEmpty) {
      return const FavoriteTextOnlyPlan(FavoriteTextOnlyReason.noMediaSource);
    }
    final _AudiobookSource? audio = await _audiobook(bookKey);
    return planAudioFavoriteMedia(
      item: item,
      cues: audio?.cues ?? const <AudioCue>[],
      audioFiles: audio?.audioFiles ?? AudiobookPlaybackFiles.none,
    );
  }

  // ── 视频 ────────────────────────────────────────────────────────────────

  Future<FavoriteBatchMineOutcome> _mineVideo(
    FavoriteMiningItem item,
    Map<String, String> fields,
    FavoriteVideoClipPlan plan,
  ) async {
    final bool tagTitles = _prefs.autoAddBookNameToTags;
    String? audioFailure;
    final ImmersionMiningResult res = await ImmersionMiningEngine().mine(
      ImmersionMiningRequest(
        fields: fields,
        mediaSource: plan.filePath,
        clipStartMs: plan.startMs,
        clipEndMs: plan.endMs,
        stillFrameAtMs: plan.startMs,
        sentence: item.sentence,
        cueSentence: item.sentence.isEmpty ? null : item.sentence,
        // 收藏那一刻冻结的主 / 副字幕原文（v187）：与视频页即时制卡同一份载体。
        // 收藏只冻结了整句的区间，逐句时间就是这一句占满片段。
        subtitleTracks: SubtitleTrackTexts.ofStored(
          primary: item.subtitleTracks?.primary,
          secondary: item.subtitleTracks?.secondary,
          cues: <SubtitleCueTiming>[
            if (item.sentence.isNotEmpty)
              SubtitleCueTiming(
                text: item.sentence,
                startMs: plan.startMs,
                endMs: plan.endMs,
              ),
          ],
        ),
        documentTitle: plan.documentTitle.isEmpty ? null : plan.documentTitle,
        source: AnkiMiningSource.video,
        bookTitleTag: tagTitles
            ? BaseAnkiRepository.sanitizeTitleTag(plan.titleTag)
            : null,
        imageMode: _prefs.videoMiningImageMode,
        animatedFormat: _prefs.videoMiningAnimatedFormat,
        stillFormat: _prefs.videoMiningStillFormat,
      ),
      compression: _compression(),
      tempDir: AppPaths.sessionTempDirectory().then((Directory d) => d.path),
      repo: repo,
      onAudioFailure: (String summary) => audioFailure ??= summary,
    );
    if (res.aborted) {
      // 与视频页同一纪律：应带句子音频却抽不出来 → 不建无音频的卡，如实报原因。
      final String reason =
          res.abortReason ??
          (audioFailure == null
              ? 'sentence audio export failed'
              : 'sentence audio export failed: $audioFailure');
      ErrorLogService.instance.log(
        'FavoriteBatchMining.video',
        reason,
        StackTrace.current,
      );
      return FavoriteBatchMineOutcome(
        FavoriteBatchItemResult(
          status: FavoriteBatchItemStatus.failed,
          message: reason,
        ),
      );
    }
    final Object? outcome = res.outcome;
    if (outcome is! MineOutcome) {
      return const FavoriteBatchMineOutcome(
        FavoriteBatchItemResult(
          status: FavoriteBatchItemStatus.failed,
          message: 'mining engine returned no outcome',
        ),
      );
    }
    return _land(
      item,
      fields,
      outcome,
      documentTitle: plan.documentTitle,
      statTitle: plan.titleTag,
    );
  }

  // ── 书 / 有声书 / 歌词 ──────────────────────────────────────────────────

  Future<FavoriteBatchMineOutcome> _mineWithAudio(
    FavoriteMiningItem item,
    Map<String, String> fields,
    FavoriteAudioClipPlan plan,
  ) async {
    final MiningMediaCompression compression = _compression();
    final Directory tempDir = await createScratchTemp(
      'fushi_favorite_mine_audio_',
    );
    try {
      String? failure;
      final String? audioPath = await TtsChannel.instance.extractAudioSegment(
        inputPath: plan.audioFilePath,
        startMs: plan.startMs,
        endMs: plan.endMs,
        outputPath: p.join(
          tempDir.path,
          'sentence.${compression.audioFormat.extension}',
        ),
        audioChannels: compression.audioChannels,
        audioBitrate: compression.audioBitrate,
        onFailure: (String summary) => failure ??= summary,
      );
      if (audioPath == null) {
        // 与阅读器同一纪律：有有声书、定位也对上了，却截不出音频 → 不悄悄降成
        // 纯文字卡，报失败让用户知道（多半是 ffmpeg 缺失 / 音频文件被移走）。
        final String reason = failure == null
            ? 'sentence audio export failed'
            : 'sentence audio export failed: $failure';
        ErrorLogService.instance.log(
          'FavoriteBatchMining.audio',
          reason,
          StackTrace.current,
        );
        return FavoriteBatchMineOutcome(
          FavoriteBatchItemResult(
            status: FavoriteBatchItemStatus.failed,
            message: reason,
          ),
        );
      }
      final _TextContext base = await _textContext(item);
      return await _mineWithContext(
        item,
        fields,
        base.withSentenceAudio(audioPath),
      );
    } finally {
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (e, stack) {
        ErrorLogService.instance.log('FavoriteBatchMining.cleanup', e, stack);
      }
    }
  }

  Future<FavoriteBatchMineOutcome> _mineWithContext(
    FavoriteMiningItem item,
    Map<String, String> fields,
    _TextContext context, {
    bool originalAudioMissed = false,
    FavoriteTextOnlyReason? textOnlyReason,
  }) async {
    final MineOutcome outcome = await repo.mineEntry(
      rawPayloadJson: jsonEncode(fields),
      context: context.toAnki(item, originalAudioMissed: originalAudioMissed),
    );
    return _land(
      item,
      fields,
      outcome,
      documentTitle: context.documentTitle,
      statTitle: context.statTitle,
      textOnlyReason: textOnlyReason,
    );
  }

  /// 纯文字卡 / 有声书卡共用的上下文：句子、卡片标题、封面、书名标签。
  Future<_TextContext> _textContext(FavoriteMiningItem item) async {
    final String? bookKey = item.bookKey;
    String rawTitle = item.bookTitle ?? '';
    String? coverPath;
    bool nsfwCover = false;
    if (item.isVideo && bookKey != null && bookKey.isNotEmpty) {
      final VideoBookRow? row = await _videoRow(bookKey);
      if (rawTitle.isEmpty) rawTitle = row?.title ?? '';
      return _TextContext(
        documentTitle: rawTitle,
        statTitle: rawTitle,
        titleTag: rawTitle,
        tagTitle: _prefs.autoAddBookNameToTags,
      );
    }
    if (!item.isVideo &&
        item.source != kFavoriteSentenceSourceWeb &&
        bookKey != null &&
        bookKey.isNotEmpty) {
      final EpubBookRow? book = await _epubRow(bookKey);
      if (book != null) {
        if (rawTitle.isEmpty) rawTitle = book.title;
        coverPath = ReaderFushiSource.resolveCoverFilePath(
          extractDir: rootRegistry.localPathOrEmpty(book.extractDir),
          coverPath: book.coverPath,
        );
        // NSFW 书 +「制卡图片也模糊」：与阅读器制卡同一判定（存原图、卡面遮住）。
        nsfwCover = await shouldMaskNsfwCardImage(
          db: appModel.database,
          path: coverPath,
          maskCardImages: _prefs.blurNsfwCardImages,
          kind: TagHostKind.epub,
          entryKey: bookKey,
        );
      }
    }
    // 卡片上给人看的标题过显示门面（与阅读器 `displayTitleForBook` 同口径）；统计
    // 聚合键仍用原始标题（身份语境，见阅读器 mining.part.dart 的 P4 注释）。
    final String documentTitle = rawTitle.isEmpty
        ? ''
        : displayTitleForBook(bookKey: bookKey, rawTitle: rawTitle);
    return _TextContext(
      documentTitle: documentTitle,
      statTitle: rawTitle,
      titleTag: documentTitle,
      tagTitle: _prefs.autoAddBookNameToTags,
      coverPath: coverPath,
      nsfwCover: nsfwCover,
    );
  }

  // ── 落卡收尾 ──────────────────────────────────────────────────────────────

  Future<FavoriteBatchMineOutcome> _land(
    FavoriteMiningItem item,
    Map<String, String> fields,
    MineOutcome outcome, {
    required String documentTitle,
    required String statTitle,
    FavoriteTextOnlyReason? textOnlyReason,
  }) async {
    // describeMineOutcome 的 error 分支自己写 ErrorLogService（logMineFailure）。
    final described = describeMineOutcome(outcome);
    switch (outcome.result) {
      case MineResult.success:
        if (described.record) {
          await _recordLanded(
            item,
            fields,
            outcome.note,
            documentTitle: documentTitle,
            statTitle: statTitle,
          );
        }
        return FavoriteBatchMineOutcome(
          FavoriteBatchItemResult(
            status: FavoriteBatchItemStatus.added,
            note: outcome.note,
            textOnlyReason: textOnlyReason,
            message: favoriteBatchAddedMessage(outcome),
          ),
        );
      case MineResult.queued:
        // Anki 暂不可达，卡已冻结进待发队列、稍后自动补发：对批量结果而言与
        // 成功同待遇（记账、计入已添加），message 说明它还没进 Anki。
        if (described.record) {
          await _recordLanded(
            item,
            fields,
            outcome.note,
            documentTitle: documentTitle,
            statTitle: statTitle,
          );
        }
        return FavoriteBatchMineOutcome(
          FavoriteBatchItemResult(
            status: FavoriteBatchItemStatus.added,
            textOnlyReason: textOnlyReason,
            message: described.message,
          ),
        );
      case MineResult.duplicate:
        return FavoriteBatchMineOutcome(
          FavoriteBatchItemResult(
            status: FavoriteBatchItemStatus.duplicate,
            message: described.message,
          ),
        );
      case MineResult.notConfigured:
        return FavoriteBatchMineOutcome(
          FavoriteBatchItemResult(
            status: FavoriteBatchItemStatus.failed,
            message: described.message,
          ),
          abortBatch: true,
        );
      case MineResult.error:
        return FavoriteBatchMineOutcome(
          FavoriteBatchItemResult(
            status: FavoriteBatchItemStatus.failed,
            message: described.message,
          ),
          // 字段映射整体为空 / 首字段为空是配置问题，后面每一条都会同样失败：
          // 与 notConfigured 同待遇整批中止，只报一次（反馈 AGLC0BuaKB）。复习库在换代途中
          // （BUG-5085）同理：升级完成前每一条都写不进去。
          abortBatch:
              isFieldMappingConfigError(outcome.errorCode) ||
              isSrsGenerationErrorCode(outcome.errorCode),
        );
    }
  }

  /// 与手动制卡成功时同两笔账：制卡统计（按书）+ 制卡历史（带收藏锚点，可回跳）。
  /// best-effort：记账失败不影响「卡已写入」这个事实。
  Future<void> _recordLanded(
    FavoriteMiningItem item,
    Map<String, String> fields,
    AnkiNoteHandle? note, {
    required String documentTitle,
    required String statTitle,
  }) async {
    final String source = statSourceOf(item);
    final String? bookKey = item.bookKey == null || item.bookKey!.isEmpty
        ? null
        : item.bookKey;
    try {
      await _db.recordMiningEvent(
        bookKey: bookKey,
        title: statTitle,
        sourceType: source,
        at: _now(),
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('FavoriteBatchMining.stats', e, stack);
    }
    // 收藏的锚点沿用收藏句 wire 口径（视频 = cue 起点 / 时长毫秒复用在
    // normCharOffset / normCharLength），制卡历史 v132 起各占一列：边界上拆开。
    final bool timeAxis =
        item.isVideo ||
        item.sourceKind == SentenceSourceKind.music ||
        item.sourceKind == SentenceSourceKind.web;
    try {
      await _db.addMinedSentence(
        source: minedSentenceSourceOf(item),
        dateKey: await _db.resolveActiveStatDateKey(DateTime.now()),
        expression: fields['expression'] ?? item.expression,
        reading: fields['reading'] ?? item.reading,
        glossary: fields['glossary'] ?? '',
        sentence: item.sentence,
        documentTitle: documentTitle.isEmpty ? null : documentTitle,
        bookKey: bookKey,
        sectionIndex: item.sectionIndex,
        normCharOffset: timeAxis ? null : item.normCharOffset,
        normCharLength: timeAxis ? null : item.normCharLength,
        positionMs: timeAxis ? item.normCharOffset : null,
        durationMs: timeAxis ? item.normCharLength : null,
        note: note?.stored,
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('FavoriteBatchMining.history', e, stack);
    }
  }

  MiningMediaCompression _compression() => MiningMediaCompression.resolve(
    imageTier: _prefs.miningImageQuality,
    audioTier: _prefs.miningAudioQuality,
    audioFormat: _prefs.miningAudioFormat,
    format: _prefs.videoMiningAnimatedFormat,
  );

  // ── 按 bookKey 缓存的查库 ─────────────────────────────────────────────────

  Future<VideoBookRow?> _videoRow(String bookUid) => _videoCache.putIfAbsent(
    bookUid,
    () => VideoBookRepository(_db).getByBookUid(bookUid),
  );

  Future<EpubBookRow?> _epubRow(String bookKey) =>
      _epubCache.putIfAbsent(bookKey, () => _db.getEpubBook(bookKey));

  Future<_AudiobookSource?> _audiobook(String bookKey) =>
      _audiobookCache.putIfAbsent(bookKey, () => _loadAudiobook(bookKey));

  /// 这本书的有声书按单一身份取（v183 I1），cue 与音频文件与会话启动器同一条口径
  /// （[AudiobookRepository.playbackMaterial]），收藏夹页 / 合集页同源。
  Future<_AudiobookSource?> _loadAudiobook(String bookKey) async {
    final AudiobookRepository repo = AudiobookRepository(_db);
    final AudiobookSessionRecord? record = await repo.resolveReaderBook(
      bookKey,
    );
    if (record == null) return null;
    final AudiobookPlaybackMaterial? material = await repo.playbackMaterial(
      record,
    );
    if (material == null) return null;
    return _AudiobookSource(
      cues: material.cues,
      audioFiles: material.audioFiles,
    );
  }
}

class _AudiobookSource {
  const _AudiobookSource({required this.cues, required this.audioFiles});

  final List<AudioCue> cues;

  /// 按 `audioFileIndex` 排的槽位（与播放同一个解析，缺的文件占着自己的下标）。
  final AudiobookPlaybackFiles audioFiles;
}

@immutable
class _TextContext {
  const _TextContext({
    required this.documentTitle,
    required this.statTitle,
    required this.titleTag,
    required this.tagTitle,
    this.coverPath,
    this.nsfwCover = false,
    this.sentenceAudioPath,
  });

  final String documentTitle;
  final String statTitle;
  final String titleTag;

  /// 「自动添加书名到标签」开关（落卡那一刻的值）。
  final bool tagTitle;
  final String? coverPath;

  /// 见 [AnkiMiningContext.nsfwCover]。
  final bool nsfwCover;
  final String? sentenceAudioPath;

  _TextContext withSentenceAudio(String path) => _TextContext(
    documentTitle: documentTitle,
    statTitle: statTitle,
    titleTag: titleTag,
    tagTitle: tagTitle,
    coverPath: coverPath,
    nsfwCover: nsfwCover,
    sentenceAudioPath: path,
  );

  AnkiMiningContext toAnki(
    FavoriteMiningItem item, {
    required bool originalAudioMissed,
  }) => AnkiMiningContext(
    sentence: item.sentence,
    cueSentence: sentenceAudioPath != null && item.sentence.isNotEmpty
        ? item.sentence
        : null,
    // 收藏那一刻冻结的主 / 副字幕原文（v187）。视频收藏纯文字落卡（文件不在 / 网页视频）
    // 也照样带：字幕原文是收藏时记下的文本，不依赖媒体还在不在。
    subtitleTracks: item.subtitleTracks,
    documentTitle: documentTitle.isEmpty ? null : documentTitle,
    coverPath: coverPath,
    nsfwCover: nsfwCover,
    sentenceAudioPath: sentenceAudioPath,
    originalSentenceAudioMissed: originalAudioMissed,
    source: ankiMiningSourceOf(item),
    bookTitleTag: tagTitle
        ? BaseAnkiRepository.sanitizeTitleTag(titleTag)
        : null,
  );
}
