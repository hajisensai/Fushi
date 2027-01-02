/// 「刮削完成 → 给缺字幕的视频自动补字幕」。
///
/// 为什么这件事必须挂在刮削后面，而不是继续让用户去播放页一集集点：
/// 刮削是**全仓唯一一处真正解析出规范身份**（AniList / TMDB / Bangumi id + 日文
/// 原名）的地方。而字幕搜索的准确率几乎完全取决于身份准不准——播放页那条路拿
/// 「文件名解析出的系列名」去 AniList 现搜，中文译名 + 季度 + 篇名长串在 AniList
/// 必然 0 结果。刮削已经把答案算出来了，字幕侧却重新猜一遍，这是纯粹的浪费。
///
/// 边界：
/// - **只补缺的**，绝不覆盖任何已有字幕（sidecar 或 DB 里的 subtitleSource）。
///   用户手放/手改过的字幕是不可再生的。
/// - 落 sidecar（与下载流水线同一形态），播放页按目录动态发现，不写 DB 选择——
///   这样「自动补的」和「用户选的」不会在同一个字段上打架。
/// - 全函数：任何失败都进返回值，绝不抛。调用方是 fire-and-forget 的刮削回调。
library;

import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart'
    show DatabaseWorkToken, fnv1a32Hex, fushiDebugPrint;
import 'package:fushi_audio/fushi_audio_core.dart' show decodeTextBytes;
import 'package:path/path.dart' as p;

import 'package:fushi_cli/fushi_cli.dart' show AiWriteBack;
import 'package:fushi_engine/ai/ai_agent_route.dart' show AiAskTarget;
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/foundation/work_cancel.dart';
import 'package:fushi_engine/media/video/video_member_file.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/ai_video_search_assistant.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_registry.dart';
import 'package:fushi_engine/media/video/subtitle/embedded_reference_subtitle_sync.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_language_preference.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_timing_check.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_user_choices.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';
import 'package:fushi_engine/media/video/video_duration_probe.dart';
import 'package:fushi_engine/media/video/video_sidecar.dart'
    show listSidecarSubtitles, ownedSidecarSuffix, sidecarSubtitleLanguageTag;
import 'package:fushi_engine/media/video/subtitle/subtitle_content_language.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_work_identity.dart';

/// 一个待补字幕的视频。身份来自刮削，不是从文件名现猜的。
class SubtitleBackfillTarget {
  const SubtitleBackfillTarget({
    required this.bookUid,
    required this.videoPath,
    required this.media,
    this.hasExistingSubtitle = false,
    this.scrapedRuntimeMinutes,
    this.contentLanguage,
    this.originalLanguage,
    this.explicitLanguage,
    this.managedSubtitleDirectory,
  });

  /// 视频稳定身份（`VideoBooks.bookUid`），只用于日志与调用方对账。
  final String bookUid;

  /// 视频绝对路径。sidecar 落在它旁边。
  final String videoPath;

  /// 刮削解析出的规范身份（含 season/episode）。**这是本模块存在的理由。**
  final VideoMediaReference media;

  /// DB 里是否已记了字幕来源。调用方查（本模块不碰 DB），为 true 时直接跳过。
  final bool hasExistingSubtitle;

  /// 刮削元数据里的播出时长（分钟）。ffprobe 探不到时的兜底时长来源。
  final int? scrapedRuntimeMinutes;

  /// 用户对本视频**手动指定**的内容语言（`VideoBooks.language`，BCP-47）。
  /// 选字幕语言时压过一切自动判断。
  final String? contentLanguage;

  /// 刮削出的作品原语言（TMDB `original_language` 等）。[contentLanguage] 没设时
  /// 的第二档；比 mkv 音轨 tag 可靠（打包者常写错或不写）。
  final String? originalLanguage;

  /// 用户对**这部作品**明确选过的字幕语言（每系列记忆 `jimaku_pref_langs`，AI 下载
  /// 与字幕工作台都写它）。非空即硬过滤 + 排序首选，压过全局默认字幕语言；
  /// 与 [contentLanguage] 不同：那是「视频说什么语言」，这是「要什么语言的字幕」。
  final String? explicitLanguage;

  /// 原盘成员（蓝光整卷 / 分集 `.mpls`、DVD title）的字幕不落在盘目录里——
  /// `BDMV/PLAYLIST/` 不是播放页发现 sidecar 的目录，也不该往用户的盘里塞文件
  /// ——改落这个 app 托管目录（`video_subtitles/`，[managedDiscSubtitleFileName]），
  /// 由调用方登记成 `subtitleSource`（否则播放页找不到它）。null = 普通文件，落
  /// sidecar。
  final String? managedSubtitleDirectory;

  /// 是不是原盘成员（字幕落 [managedSubtitleDirectory]）。
  bool get isDiscMember => managedSubtitleDirectory != null;

  /// 「库里已有字幕源」不再挡这一次（整库补字幕已经按语言判过缺口：库里选着的是
  /// 别种语言 / 已不在的文件时仍要补）。其余不变；同目录 / 托管目录里已有目标语言
  /// 文件的保护照旧。
  SubtitleBackfillTarget withoutExistingSubtitleBlock() =>
      SubtitleBackfillTarget(
        bookUid: bookUid,
        videoPath: videoPath,
        media: media,
        scrapedRuntimeMinutes: scrapedRuntimeMinutes,
        contentLanguage: contentLanguage,
        originalLanguage: originalLanguage,
        explicitLanguage: explicitLanguage,
        managedSubtitleDirectory: managedSubtitleDirectory,
      );

  /// 换一份身份，其余不变。
  SubtitleBackfillTarget withMedia(VideoMediaReference media) =>
      SubtitleBackfillTarget(
        bookUid: bookUid,
        videoPath: videoPath,
        media: media,
        hasExistingSubtitle: hasExistingSubtitle,
        scrapedRuntimeMinutes: scrapedRuntimeMinutes,
        contentLanguage: contentLanguage,
        originalLanguage: originalLanguage,
        explicitLanguage: explicitLanguage,
        managedSubtitleDirectory: managedSubtitleDirectory,
      );
}

/// 单个目标的补字幕结果。
enum SubtitleBackfillOutcome {
  /// 补上了，[SubtitleBackfillResult.installedPath] 是落盘路径。
  installed,

  /// 已经有字幕了（sidecar 或 DB），**没动它**。
  alreadyHasSubtitle,

  /// 搜索没有任何候选。
  noCandidate,

  /// 有候选但全都没通过校验：不是这部作品、不是要的语言、或时长/内容对不上。
  allCandidatesRejected,

  /// 视频文件不在了 / 目录读不了 / 写盘失败。
  failed,
}

/// 补字幕结果（全函数返回值，不抛）。
class SubtitleBackfillResult {
  const SubtitleBackfillResult(
    this.outcome, {
    this.installedPath,
    this.language,
    this.detail,
  });

  final SubtitleBackfillOutcome outcome;
  final String? installedPath;
  final String? language;

  /// 失败/拒收的可读原因。
  final String? detail;

  bool get installed => outcome == SubtitleBackfillOutcome.installed;
}

/// 真下载前对候选做一次**可选**的重排（当前只有 AI 重排接这条缝，见
/// `ai_video_search_assistant.dart` 的 `aiSubtitleBackfillReorder`）。
///
/// 返回值必须是入参的**全量排列**——它只改顺序、不改集合，[VideoSubtitleBackfillService.maxCandidates]
/// 的语义（最多真下几条）不受影响。抛异常按「原序」处理。
typedef SubtitleBackfillReorder =
    Future<List<VideoSubtitleCandidate>> Function(
      List<VideoSubtitleCandidate> candidates,
      SubtitleBackfillTarget target,
    );

/// 给刮削后仍缺字幕的视频自动补一条字幕。
class VideoSubtitleBackfillService {
  VideoSubtitleBackfillService({
    required this.registry,
    Iterable<String> preferredLanguages = const <String>[],
    this.defaultContentLanguage,
    this.maxCandidates = 4,
    this.aiReorder,
    this.subtitleAligner,
    this.preferredFormat,
    SubtitleSearchLedger? ledger,
  }) : ledger = ledger ?? subtitleSearchLedger,
       preferredLanguages = List<String>.unmodifiable(preferredLanguages);

  final VideoSubtitleRegistry registry;

  /// 用户固定的字幕格式（每次现读）；null = 不按格式排。
  final SubtitleFormatChoice? Function()? preferredFormat;

  /// 每次搜索的结论记在这里，「没搜过就识别」据此拦下。
  final SubtitleSearchLedger ledger;

  /// 写 sidecar 前按视频内嵌字幕轨对时间轴；null = 不对齐。
  final AutomaticSubtitleAligner? subtitleAligner;

  /// 用户在设置里**显式**选的字幕语言。非空即硬过滤（进搜索请求）。
  final List<String> preferredLanguages;

  /// 设置·外观·排版里的默认内容语言；视频没有可读语言时的最后一档。
  final String? defaultContentLanguage;

  /// 最多真下几条候选做校验。理由同下载流水线的
  /// `kSubtitleVerifyMaxCandidates`：候选可能几十条，全下一遍是对来源站的滥用。
  final int maxCandidates;

  /// 真下载前的可选重排（AI）。null = 按语言偏好排完就取前 [maxCandidates] 条。
  final SubtitleBackfillReorder? aiReorder;

  /// [format] 只管这一次，不给就用 [preferredFormat]。
  Future<SubtitleBackfillResult> backfill(
    SubtitleBackfillTarget target, {
    SubtitleFormatChoice? format,
  }) async {
    final SubtitleFormatChoice? wantedFormat =
        format ?? preferredFormat?.call();
    if (target.hasExistingSubtitle) {
      return const SubtitleBackfillResult(
        SubtitleBackfillOutcome.alreadyHasSubtitle,
      );
    }
    // 全部文件判据 async：补字幕跑在 UI isolate，视频与 sidecar 常在网络盘上，同步
    // stat / list 冷目录要数秒、冻结界面与同 isolate 的互联 host（BUG-3756）。
    if (!await _mediaExists(target)) {
      return const SubtitleBackfillResult(
        SubtitleBackfillOutcome.failed,
        detail: 'video file is gone',
      );
    }
    final File video = File(target.videoPath);
    // 目录里已经躺着 sidecar 就当已有字幕——它可能是用户手放的，也可能是下载
    // 流水线放的。两种都不该被覆盖。显式要了某种语言时只认那种语言的 sidecar
    // （[_sidecarsCovering]）：目录里一份中文字幕不代表日语字幕也有了。
    if ((await _existingSubtitles(target, video)).isNotEmpty) {
      return const SubtitleBackfillResult(
        SubtitleBackfillOutcome.alreadyHasSubtitle,
      );
    }

    final VideoSubtitleSearchRequest request;
    final ProviderBatchResult<VideoSubtitleCandidate> result;
    try {
      request = await _request(target, video);
      result = await registry.search(request);
    } on Object catch (error) {
      _recordSearch(target, SubtitleSearchFinding.failed);
      return SubtitleBackfillResult(
        SubtitleBackfillOutcome.failed,
        detail: 'subtitle search failed: $error',
      );
    }
    if (result.items.isEmpty) {
      _recordSearch(target, _findingOf(result, usable: 0));
      return SubtitleBackfillResult(
        SubtitleBackfillOutcome.noCandidate,
        detail: registry.describeEmptySearch(result, request: request),
      );
    }

    // 一次 ffprobe 拿两件事实：时长（校验用）+ 音轨语言（选语言用）。
    final VideoProbeFacts facts = await probeVideoFacts(target.videoPath);
    final KnownVideoDuration? duration = _resolveDuration(target, facts);
    // 要哪种语言：用户显式选的 > 视频自己的语言（BUG-3069）。由**这部作品**的证据
    // （显式选择 / 手动内容语言 / 刮削原语言 / 音轨 tag）解析得出就是**硬条件**
    // ——这是无人值守地往用户片子旁边落字幕，「日语片只找到印尼语字幕」的正确
    // 结果是不装，而不是悄悄装一条他没要的语言。
    //
    // 全局「默认内容语言」不是这部作品的证据（BUG-3083）：用户设了 ja，不代表这部
    // 没有语言资料的英语片要日文字幕。它只参与排序（[ranking]），不做硬拒——否则
    // 英语片的英文字幕在下载前与正文复核两关都被拒。
    final String? preferred = resolveSubtitleDownloadLanguage(
      explicitSubtitlePreference:
          target.explicitLanguage ?? preferredLanguages.firstOrNull,
      videoContentLanguage: target.contentLanguage,
      contentMetadataLanguage:
          target.originalLanguage ?? facts.primaryAudioLanguage,
    );
    final String? ranking =
        preferred ??
        resolveSubtitleDownloadLanguage(
          globalDefaultContentLanguage: defaultContentLanguage,
        );
    String? lastRejection;
    final List<VideoSubtitleCandidate> eligible = <VideoSubtitleCandidate>[];
    for (final VideoSubtitleCandidate candidate in result.items) {
      final String? rejection = _rejectBeforeDownload(
        target,
        candidate,
        preferred,
      );
      if (rejection == null) {
        eligible.add(candidate);
        continue;
      }
      lastRejection = rejection;
      fushiDebugPrint(
        '[subtitle-backfill] skipped "${candidate.fileName}" for '
        '${target.bookUid}: $rejection',
      );
    }
    // 语言没标的候选（压缩包、文件名没写语言）也在 eligible 里，下载后按正文核；
    // 标了且对上的排前面先试。
    List<VideoSubtitleCandidate> ordered = rankSubtitleCandidates(
      eligible,
      language: ranking,
      format: wantedFormat,
    );
    // AI 重排只在语言排序之后、截 maxCandidates 之前插一刀：它决定的是「先下哪几条」，
    // 不改集合也不改上限。失败 / 未配置 / 返回的不是全量排列都退回本地顺序。
    final SubtitleBackfillReorder? reorder = aiReorder;
    if (reorder != null && ordered.length > 1) {
      try {
        final List<VideoSubtitleCandidate> reordered = await reorder(
          ordered,
          target,
        );
        if (reordered.length == ordered.length &&
            reordered.toSet().containsAll(ordered)) {
          // 用户固定的格式压过 AI 的排序；没固定时 AI 说了算。
          ordered =
              wantedFormat == null || wantedFormat == SubtitleFormatChoice.any
              ? reordered
              : rankSubtitleCandidates(
                  reordered,
                  language: ranking,
                  format: wantedFormat,
                );
        }
      } on Object catch (error) {
        fushiDebugPrint(
          '[subtitle-backfill] ai reorder failed for '
          '${target.bookUid}: $error',
        );
      }
    }
    bool downloadFailed = false;
    final int limit = ordered.length < maxCandidates
        ? ordered.length
        : maxCandidates;
    // 结论等试完再记，而且只记一次。
    SubtitleSearchFinding finding = _findingOf(result, usable: ordered.length);
    try {
      for (int i = 0; i < limit; i++) {
        final VideoSubtitleCandidate candidate = ordered[i];
        final VideoSubtitleDownload download;
        try {
          download = await registry.download(candidate);
        } on Object catch (error) {
          lastRejection = 'download failed: $error';
          downloadFailed = true;
          continue;
        }
        final String text = await decodeTextBytes(download.bytes);
        final String? languageRejection = _rejectDownloadedLanguage(
          download,
          text,
          preferred,
        );
        if (languageRejection != null) {
          lastRejection = languageRejection;
          fushiDebugPrint(
            '[subtitle-backfill] rejected "${candidate.fileName}" for '
            '${target.bookUid}: $languageRejection',
          );
          continue;
        }
        final SubtitleTimingCheck check = checkSubtitleTiming(
          summarizeSubtitleTiming(text),
          video: duration,
        );
        if (check.rejected) {
          lastRejection = check.detail;
          fushiDebugPrint(
            '[subtitle-backfill] rejected "${candidate.fileName}" for '
            '${target.bookUid}: ${check.detail}',
          );
          continue;
        }
        try {
          final String dest = await _sidecarDest(target, video, download);
          if (!await _writeSidecar(target, video, download, dest)) {
            return _sameNameExists(dest);
          }
          return SubtitleBackfillResult(
            SubtitleBackfillOutcome.installed,
            installedPath: dest,
            language: download.language,
          );
        } on Object catch (error) {
          return SubtitleBackfillResult(
            SubtitleBackfillOutcome.failed,
            detail: 'sidecar write failed: $error',
          );
        }
      }
      // 能下的都试过、都不是这个视频的：等于没有。还有没试的或下载失败的不能这么说。
      if (limit == ordered.length && !downloadFailed) {
        finding = _findingOf(result, usable: 0);
      }
    } finally {
      _recordSearch(target, finding);
    }
    return SubtitleBackfillResult(
      SubtitleBackfillOutcome.allCandidatesRejected,
      detail: lastRejection,
    );
  }

  void _recordSearch(
    SubtitleBackfillTarget target,
    SubtitleSearchFinding finding,
  ) => ledger.recordSearch(target.bookUid, searchLanguageOf(target), finding);

  /// 给 [target] 找的是哪种语言的字幕：搜索按它记账，接着识别也要用同一种；null = 没限定。
  String? searchLanguageOf(SubtitleBackfillTarget target) =>
      target.explicitLanguage ?? preferredLanguages.firstOrNull;

  /// 有来源报错时，空结果不能当成没有。
  static SubtitleSearchFinding _findingOf(
    ProviderBatchResult<VideoSubtitleCandidate> result, {
    required int usable,
  }) => usable > 0
      ? SubtitleSearchFinding.found
      : result.failures.isEmpty
      ? SubtitleSearchFinding.none
      : SubtitleSearchFinding.failed;

  /// 自动补与手动搜共用的检索请求：身份、季集号、语言硬过滤、文件指纹。
  ///
  /// [query] / [episode] 只给手动搜用：覆盖检索词（身份 id 照旧带上）与集号。
  Future<VideoSubtitleSearchRequest> _request(
    SubtitleBackfillTarget target,
    File video, {
    String? query,
    int? episode,
  }) async {
    final int? wantedEpisode = episode ?? target.media.episode;
    return VideoSubtitleSearchRequest(
      media: target.media,
      query: query,
      season: target.media.season,
      episode: wantedEpisode,
      languages: target.explicitLanguage == null
          ? preferredLanguages
          : <String>[target.explicitLanguage!],
      // 原盘成员没有文件指纹：路径背后是 `.mpls` 播放列表（几百字节的片段表），
      // 它的大小与 moviehash 对来源站都是噪声，报上去只会把命中排序带偏。
      fingerprint: target.isDiscMember
          ? null
          : LocalVideoFingerprint(
              fileSize: await video.length(),
              fileName: p.basename(video.path),
              openSubtitlesMovieHash: await computeOpenSubtitlesMovieHash(
                video.path,
              ),
            ),
    );
  }

  /// 手动搜：与 [backfill] 同一个请求，但只列候选、不下载不校验（用户自己挑）。
  /// 视频文件不在时抛 [FileSystemException]。
  Future<ProviderBatchResult<VideoSubtitleCandidate>> search(
    SubtitleBackfillTarget target, {
    String? query,
    int? episode,
  }) async {
    if (!await _mediaExists(target)) {
      throw FileSystemException('video file is gone', target.videoPath);
    }
    final File video = File(target.videoPath);
    final ProviderBatchResult<VideoSubtitleCandidate> result;
    try {
      result = await registry.search(
        await _request(target, video, query: query, episode: episode),
      );
    } on Object {
      _recordSearch(target, SubtitleSearchFinding.failed);
      rethrow;
    }
    _recordSearch(
      target,
      _findingOf(
        result,
        usable: result.items
            .where(
              (VideoSubtitleCandidate c) =>
                  !checkSubtitleWork(target.media, c).rejected,
            )
            .length,
      ),
    );
    return result;
  }

  /// 手动挑：用户点名的这一条直接下载落 sidecar，跳过作品 / 语言 / 时长的自动拒收
  /// （那些是无人值守时的保护，用户亲手选的就以他为准）。仍然**不覆盖**已有的同名
  /// 字幕文件。
  Future<SubtitleBackfillResult> install(
    SubtitleBackfillTarget target,
    VideoSubtitleCandidate candidate,
  ) async {
    if (!await _mediaExists(target)) {
      return const SubtitleBackfillResult(
        SubtitleBackfillOutcome.failed,
        detail: 'video file is gone',
      );
    }
    final File video = File(target.videoPath);
    final VideoSubtitleDownload download;
    try {
      download = await registry.download(candidate);
    } on Object catch (error) {
      return SubtitleBackfillResult(
        SubtitleBackfillOutcome.failed,
        detail: 'download failed: $error',
      );
    }
    final String dest = await _sidecarDest(target, video, download);
    if (await File(dest).exists()) return _sameNameExists(dest);
    try {
      if (!await _writeSidecar(target, video, download, dest)) {
        return _sameNameExists(dest);
      }
      return SubtitleBackfillResult(
        SubtitleBackfillOutcome.installed,
        installedPath: dest,
        language: download.language,
      );
    } on Object catch (error) {
      return SubtitleBackfillResult(
        SubtitleBackfillOutcome.failed,
        detail: 'sidecar write failed: $error',
      );
    }
  }

  /// 下载前就能判死的候选：不是这部作品（BUG-3068），或来源标明了别的语言
  /// （BUG-3069）。返回拒收原因；能进下载环节返回 null。
  ///
  /// 放在下载之前不只是省流量：OpenSubtitles 的下载计配额，错作品 / 错语言的
  /// 候选此前会白白吃掉前 [maxCandidates] 个名额，把真正对的那条挤出窗口。
  String? _rejectBeforeDownload(
    SubtitleBackfillTarget target,
    VideoSubtitleCandidate candidate,
    String? preferred,
  ) {
    final SubtitleWorkCheck work = checkSubtitleWork(target.media, candidate);
    if (work.rejected) return work.detail;
    final String? declared = normalizeSubtitleLanguageCode(candidate.language);
    if (preferred != null && declared != null && declared != preferred) {
      return 'subtitle language is $declared, wanted $preferred';
    }
    return null;
  }

  /// 下载后的语言复核：解包挑出的文件可能另标了语言，文件名标签也常是错的
  /// （上传者套模板）——正文是权威（[detectSubtitleContentLanguage]）。
  String? _rejectDownloadedLanguage(
    VideoSubtitleDownload download,
    String text,
    String? preferred,
  ) {
    if (preferred == null) return null;
    final String? declared = normalizeSubtitleLanguageCode(download.language);
    if (declared != null && declared != preferred) {
      return 'subtitle language is $declared, wanted $preferred';
    }
    final SubtitleContentLanguage content = detectSubtitleContentLanguage(text);
    if (subtitleContentContradictsLanguage(content, preferred)) {
      return 'subtitle text reads as ${content.name}, wanted $preferred';
    }
    return null;
  }

  /// 时长来源优先级：ffprobe 探到的真实容器时长 > 刮削的播出时长 > 未知。
  ///
  /// 顺序不能反：刮削 runtime 是**播出时长**（含广告位、只精确到分钟），拿它当
  /// 精确事实会误伤（见 [VideoDurationSource]）。它只在探不到时兜底。
  KnownVideoDuration? _resolveDuration(
    SubtitleBackfillTarget target,
    VideoProbeFacts facts,
  ) {
    final int? probed = facts.durationMs;
    if (probed != null) return KnownVideoDuration.probed(probed);
    final int? runtime = target.scrapedRuntimeMinutes;
    if (runtime != null && runtime > 0) {
      return KnownVideoDuration.scrapedRuntime(runtime * 60 * 1000);
    }
    return null;
  }

  /// 媒体在不在：原盘成员（虚拟分集 `.pNN.mpls`、DVD title）换成它背后真实存在的
  /// 播放列表 / 盘根判（[hasLocalMediaFile]）；普通文件按路径本身判。
  static Future<bool> _mediaExists(SubtitleBackfillTarget target) =>
      target.isDiscMember
      ? hasLocalMediaFile(target.videoPath)
      : videoPathFileExists(target.videoPath);

  /// 已有、会挡住这次补字幕的字幕文件名。
  ///
  /// - 原盘成员：只看托管目录里这一条自己的那份（盘目录里的文件不是它的 sidecar）；
  /// - 普通文件：同目录 sidecar；[SubtitleBackfillTarget.explicitLanguage] 非空时只算
  ///   那种语言的（[_sidecarsCovering]）。
  Future<List<String>> _existingSubtitles(
    SubtitleBackfillTarget target,
    File video,
  ) async {
    final String? wanted = normalizeSubtitleLanguageCode(
      target.explicitLanguage,
    );
    final String? managed = target.managedSubtitleDirectory;
    if (managed != null) {
      final String prefix = managedDiscSubtitleStem(target.bookUid);
      final List<String> names = <String>[];
      try {
        final Directory dir = Directory(managed);
        if (!await dir.exists()) return names;
        await for (final FileSystemEntity entity in dir.list()) {
          if (entity is! File) continue;
          final String name = p.basename(entity.path);
          final String? tag = sidecarSubtitleLanguageTag(prefix, name);
          if (tag == null) continue;
          if (wanted == null || normalizeSubtitleLanguageCode(tag) == wanted) {
            names.add(name);
          }
        }
      } on FileSystemException {
        return const <String>['<unreadable>'];
      }
      return names;
    }
    try {
      final List<String> names = listSidecarSubtitles(
        p.basenameWithoutExtension(video.path),
        await _dirFileNames(video),
      );
      if (wanted == null) return names;
      return await _sidecarsCovering(video, names, wanted);
    } on FileSystemException {
      // 目录读不了就当「不确定有没有」，按有处理——宁可不补，也不能覆盖。
      return const <String>['<unreadable>'];
    }
  }

  /// [names] 里算得上 [wanted] 语言的 sidecar：标了语言就按标记；没标的读正文判
  /// （[detectSubtitleContentLanguage]），正文判不出或读不动的一律算（宁可不补）。
  static Future<List<String>> _sidecarsCovering(
    File video,
    List<String> names,
    String wanted,
  ) async {
    final String stem = p.basenameWithoutExtension(video.path);
    final List<String> out = <String>[];
    for (final String name in names) {
      final String? tag = sidecarSubtitleLanguageTag(stem, name);
      final String? code = normalizeSubtitleLanguageCode(tag);
      if (code != null) {
        if (code == wanted) out.add(name);
        continue;
      }
      try {
        final String text = await decodeTextBytes(
          await File(p.join(video.parent.path, name)).readAsBytes(),
        );
        if (!subtitleContentContradictsLanguage(
          detectSubtitleContentLanguage(text),
          wanted,
        )) {
          out.add(name);
        }
      } on FileSystemException {
        out.add(name);
      }
    }
    return out;
  }

  Future<List<String>> _dirFileNames(File video) async => <String>[
    await for (final FileSystemEntity entity in video.parent.list())
      if (entity is File) p.basename(entity.path),
  ];

  /// 这次下载要落的 sidecar 路径：[sidecarPathFor] 带上同目录文件名，名字会被 stem
  /// 更长的同目录视频认领时退回无语言标记（[ownedSidecarSuffix]）。目录读不了就按
  /// 原名（后面的写入照样会失败 / 被同名检查挡住）。
  Future<String> _sidecarDest(
    SubtitleBackfillTarget target,
    File video,
    VideoSubtitleDownload download,
  ) async {
    final String? managed = target.managedSubtitleDirectory;
    if (managed != null) {
      return p.join(
        managed,
        managedDiscSubtitleFileName(target.bookUid, download),
      );
    }
    List<String> names = const <String>[];
    try {
      names = await _dirFileNames(video);
    } on FileSystemException {
      names = const <String>[];
    }
    return sidecarPathFor(video.path, download, dirFiles: names);
  }

  /// 同名 sidecar 已经在了：不是这次写的，报 [SubtitleBackfillOutcome.alreadyHasSubtitle]
  /// ——报成 installed 会让调用方（撤销「删掉刚装的字幕」、成功提示）把用户原有的
  /// 那份当成这次的产物（BUG-3783）。
  static SubtitleBackfillResult _sameNameExists(String path) =>
      SubtitleBackfillResult(
        SubtitleBackfillOutcome.alreadyHasSubtitle,
        installedPath: path,
        detail: 'a subtitle file with the same name already exists',
      );

  /// 落 sidecar 到 [target]（[_sidecarDest]）。**已存在同名文件就不写**（上面已经
  /// 查过整目录的 sidecar，这里是防并发的第二道）。返回 true = 这次真写了；false =
  /// 同名文件已在（写之前就在，或对齐期间被别人落下），什么都没写。
  Future<bool> _writeSidecar(
    SubtitleBackfillTarget backfillTarget,
    File video,
    VideoSubtitleDownload download,
    String target,
  ) async {
    final File dest = File(target);
    if (await dest.exists()) return false;
    await dest.parent.create(recursive: true);
    // 先写临时文件再 rename：半截字幕文件比没有字幕更糟——播放页会把它当成
    // 一条可用字幕加载，用户看到的是「字幕只有前三句」。
    final File temp = File('$target.fushi.tmp');
    final AutomaticSubtitleAligner? aligner = subtitleAligner;
    // 后台自动路径：网络路径（UNC / smb:// …）不抽内嵌轨——整片 demux 走网络等于
    // 把整部视频拉一遍。原样写。原盘成员也原样写：盘上只有图形字幕轨，没有可对的
    // 文本参照轨；版本差异由整库补字幕的「ASR 参照重定时」处理
    // （library_subtitle_fill.dart）。
    final Uint8List bytes =
        aligner == null ||
            backfillTarget.isDiscMember ||
            isNetworkMediaPath(video.path)
        ? download.bytes
        : await aligner(download.bytes, video.path);
    // 库在关时抽轨子进程已被杀掉，手里是没对齐的原稿：不落盘，下一轮重来。
    DatabaseWorkToken.current?.throwIfCancelled();
    await temp.writeAsBytes(bytes, flush: true);
    // 对齐可能要几十秒（整片抽轨）：这期间用户 / 另一条路径可能已经落了同名
    // sidecar，rename 会把它覆盖掉。再查一次，已存在就放弃这份。
    if (await dest.exists()) {
      try {
        await temp.delete();
      } catch (_) {}
      return false;
    }
    await temp.rename(target);
    return true;
  }
}

/// 一条下载结果在 [videoPath] 旁的 sidecar 路径：`<video 基名>.<lang><ext>`。纯函数。
///
/// [dirFiles] 是同目录文件名清单：`<video 基名>.<lang><ext>` 会被 stem 更长的同目录
/// 视频认领时（「最长主干认领」，[ownedSidecarSuffix]）退回 `<video 基名><ext>`，
/// 不把字幕落成别的视频的。
String sidecarPathFor(
  String videoPath,
  VideoSubtitleDownload download, {
  List<String> dirFiles = const <String>[],
}) {
  final String stem = p.basenameWithoutExtension(videoPath);
  final String suffix =
      '.${sidecarLanguageTag(download.language)}'
      '${sidecarSubtitleExtension(download.fileName)}';
  return p.join(
    p.dirname(videoPath),
    '$stem${ownedSidecarSuffix(stem, suffix, dirFiles)}',
  );
}

/// 原盘成员托管字幕文件名的主干：`disc-<bookUid 可读前缀>_<bookUid 全串哈希>`。纯函数。
///
/// 托管目录（`video_subtitles/`）是扁平副本池，主干带上 bookUid 才不会两张盘的
/// `00001.mpls` 撞名；只留 sidecar 后缀白名单的字符集，避免 bookUid 里的分隔符
/// 写出子目录。日文标题压完只剩下划线个数，所以身份靠哈希，前缀只给人看。
///
/// 旧版本的主干没有哈希，从文件名认不出是哪张盘的，不按名字认领；已登记成
/// `subtitleSource` 的旧文件照那条路径继续算「已有字幕」、照常播放。
String managedDiscSubtitleStem(String bookUid) {
  final String safe = bookUid.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
  return 'disc-${safe.length > 60 ? safe.substring(0, 60) : safe}'
      '_${fnv1a32Hex(utf8.encode(bookUid))}';
}

/// 原盘成员托管字幕文件名：`<主干>.<lang><ext>`（[managedDiscSubtitleStem]）。纯函数。
String managedDiscSubtitleFileName(
  String bookUid,
  VideoSubtitleDownload download,
) =>
    '${managedDiscSubtitleStem(bookUid)}.${sidecarLanguageTag(download.language)}'
    '${sidecarSubtitleExtension(download.fileName)}';

/// 语言标签归一到 sidecar 后缀白名单允许的字符集（见 `isSidecarSubtitleSuffix`：
/// `[A-Za-z0-9_-]{1,32}`）。纯函数，与那条白名单成对单测。
///
/// 不归一会开一个静默的洞：provider 给出 `ja[cc]` 这类带修饰的标签时，写出的
/// `<base>.ja[cc].srt` **不匹配 sidecar 后缀白名单** → 播放页永远发现不了它，
/// 而下一次刮削的「已有 sidecar？」检查同样看不见它 → 每刮一次多一个孤儿文件。
/// 兜底 `und`（ISO 639-2 的「未确定」），不是空串——空串会写成 `<base>..srt`。
String sidecarLanguageTag(String raw) {
  final String cleaned = raw
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9_-]'), '')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  if (cleaned.isEmpty) return 'und';
  return cleaned.length > 32 ? cleaned.substring(0, 32) : cleaned;
}

/// 只认四种可解析的文本字幕扩展名；其余一律按 `.srt` 落盘。纯函数。
///
/// 不是为了「猜格式」——播放页按扩展名路由 parser，一个 `.zip` 或 `.xyz` 后缀
/// 会让这条字幕在菜单里根本不出现。来源站给的多半确实是文本字幕。
String sidecarSubtitleExtension(String fileName) {
  final String ext = p.extension(fileName).toLowerCase();
  return const <String>{'.srt', '.ass', '.ssa', '.vtt'}.contains(ext)
      ? ext
      : '.srt';
}

// ---------------------------------------------------------------------------
// 自动补字幕的接线
// ---------------------------------------------------------------------------

/// [aiSubtitleBackfillReorder] 失败回退时诊断日志的 source tag。
const String kAiSubtitleBackfillReorderLogSource =
    'VideoSubtitleBackfill.aiReorder';

/// 挑字幕交给外部 AI 时：给哪个视频挑、怎么换上它选的那条。
AiAskTarget subtitleBackfillAskTarget(SubtitleBackfillTarget target) =>
    AiAskTarget(
      subject: <String, Object?>{'bookUid': target.bookUid},
      keys: <String>{target.bookUid},
      answeredBy: (AiWriteBack write) =>
          write.op == 'video.subtitle.download' &&
              write.result['outcome'] == SubtitleBackfillOutcome.installed.name
          ? <String>['${write.result['bookUid']}']
          : const <String>[],
      note:
          'The first candidate that passed the checks is installed without '
          'waiting for you. To use another one, undo that installation '
          'first: a download never overwrites a subtitle with the same name. '
          'When the installed one is right, tell ai.pending.done.',
      writeBack: <Map<String, Object?>>[
        <String, Object?>{
          'op': 'video.subtitle.search',
          'args': <String, Object?>{
            'bookUid': target.bookUid,
            'language': ?target.explicitLanguage,
          },
        },
        const <String, Object?>{
          'op': 'video.subtitle.download',
          'args': <String, Object?>{'id': '<candidate id from the search>'},
        },
      ],
    );

/// 给 [VideoSubtitleBackfillService.aiReorder] 用的重排闭包。
///
/// 提供商在**每次调用时**解析（用户改设置不用重建服务）；未指派或 AI 失败都回退
/// 原序——补字幕是后台任务，AI 只能锦上添花，绝不能把它变成新的失败点。
SubtitleBackfillReorder aiSubtitleBackfillReorder({
  required AiProviderResolver resolveProvider,
  AiClientFactory? clientFactory,
}) {
  return (
    List<VideoSubtitleCandidate> candidates,
    SubtitleBackfillTarget target,
  ) async {
    final AiProviderConfig? provider = resolveProvider();
    if (provider == null || candidates.length < 2) return candidates;
    final AiChatClient client =
        clientFactory?.call() ??
        AiChatClient(
          feature: AiFeature.videoSearch,
          cancelled: currentWorkCancelled,
        );
    // 在后台库工作里（自动补字幕）：库开始关就放弃在途的重排请求。
    final void Function() unlink = DatabaseWorkToken.abortOnCancel(
      client.close,
    );
    try {
      final AiRankResult rank = await subtitleBackfillAskTarget(target).run(
        () => requestAiSubtitleRank(
          client: client,
          provider: provider,
          candidates: candidates,
          context: AiSubtitleRankContext(
            media: target.media,
            localFileName: target.videoPath.split(RegExp(r'[/\\]')).last,
            episode: target.media.episode,
            preferredLanguages: <String>[
              if (target.contentLanguage?.trim().isNotEmpty == true)
                target.contentLanguage!,
            ],
          ),
        ),
      );
      return rank.reorder(candidates);
    } on AiChatFailure catch (failure) {
      // 回退原序是有意的（重排只是可选优化），但不能无痕：key 填错、额度用完时
      // 这里是唯一能让用户/开发者发现「AI 重排其实一直没生效」的地方。
      // failure.message 是已脱敏短码，可以直接进日志。
      engineLog.logDiagnostic(
        kAiSubtitleBackfillReorderLogSource,
        'AI reorder failed (${failure.message}); '
        'keeping original order of ${candidates.length} candidates '
        'for ${target.videoPath.split(RegExp(r'[/\\]')).last}',
      );
      return candidates;
    } finally {
      unlink();
      client.close();
    }
  };
}
