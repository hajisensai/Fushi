/// app 层「生成字幕」（日语 / 普通话，[VideoSubtitleLanguage]）的唯一编排（spec `2026-10-19-video-asr-llm-subtitle-pipeline`
/// 第 2、3、5、6 节 app 部分）。
///
/// 视频页面板、合集页「整季生成」、专名表编辑页与桌面 CLI（`fushi_cli video
/// subtitle-gen` / `subtitle-glossary`）**都调这一个服务**，不在 UI 与 ctl 里各写一套：
///
/// - 目标解析：一个视频条目（含播放列表各集）或一个合集 → 本机可处理的视频文件 +
///   作品上下文（[SubtitleWorkContextLoader]，没刮削时按目录 / 标题兜底）；
/// - 任务：[start] 起一个 [AppVideoSubtitleJob]（进程内同一时刻只跑一个——识别要占满
///   GPU / CPU），同时在 [videoRemoteJobs] 登记一个镜像，CLI 用 `video job <id>`
///   查进度 / 取消；
/// - 失败语义照管线：AI 请求失败 = 暂停（缓存保留，[start] 同一目标即续）、专名表
///   校验不过 = 把候选表交给用户改、取消 = 已落盘的阶段保留；
/// - 产物登记：导出的 `<视频名>.<语言>.srt` / `.<语言>.asr.srt` 在该条目**还没有字幕选择**时
///   写进 `video_books.subtitleSource`（用户自己选过的字幕 / 显式关闭不覆盖）。播放页
///   当前那集由页面自己切过去。视频已有别的 ASS 字幕（外挂或内嵌）时管线另出一份
///   套了它样式 / 位置的 `.ja.ass`，登记的是这份。
///
/// AI 边界（CLAUDE.md「AI 功能」硬边界）：没指派提供商时一个请求都不发（[start] 直接
/// 拒绝，UI 引导去「设置 › 模型 › LLM」）；发的是 ASR 文本、已有字幕的台词与专名表，
/// 不发音频；「参考画面」（[AppVideoSubtitleOptions.frames]，默认开）开着且提供商
/// 能收图时还发视频的静态画面。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:fushi/src/asr_host/asr_ai_hosts.dart'
    show buildCloudTranscriptionService;
import 'package:fushi_audio/fushi_audio_core.dart' show AudioCue;
import 'package:fushi_core/fushi_core.dart'
    show
        FushiDatabase,
        MediaCollectionRow,
        MediaKind,
        StoredSubtitleSource,
        VideoBookRow,
        declaredContentLanguage,
        localSubtitleFileOf,
        platformPathKey,
        rootRegistry,
        storedSubtitleSourceOf;
import 'package:fushi_core/sha256_digest.dart' show kSha256HexPattern;
import 'package:fushi_engine/media/video/disc/disc_angle.dart'
    show DiscAngleRef, discAnglePath, parseDiscAnglePath;
import 'package:fushi_engine/media/video/disc/disc_format.dart'
    show isDiscMemberPath;
import 'package:fushi_engine/media/video/strm_file.dart'
    show lacksLocalMediaFile;
import 'package:fushi_engine/media/video/video_member_file.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/web_knowledge.dart';
import 'package:fushi_engine/ai/web_search.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/ai_text_completer.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_ass_style_reference_loader.dart'
    show loadSubtitleStyleReference;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_evidence.dart'
    show SubtitleEvidenceTrack;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_evidence_loader.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_burned_in_evidence.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_frame_reference.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_song_lyrics.dart'
    show SubtitleLyricsFinder, buildSubtitleLyricsFinder;
import 'package:fushi_engine/media/video/video_subtitle_source.dart'
    show SubtitleTrackFile, SubtitleTrackFileFormat;
import 'package:fushi_asr_core/asr_core.dart' show AsrAudioProfile;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/moss_video_subtitle_recognizer.dart'
    show kMossSongVideoSubtitleRecognizerId;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_draft.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary_builder.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary_drift_store.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary_binding.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_pipeline_cancel.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_transcript_edit.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_work_context_loader.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_pipeline.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/media/video/video_duration_probe.dart';
import 'package:fushi_engine/media/video/video_local_files.dart'
    show isLocalVideoFilePath, localVideoFileCandidates, playlistEntryPaths;
import 'package:path/path.dart' as p;

import 'package:fushi/i18n/strings.g.dart' show t;
import 'package:fushi/src/asr_host/asr_host.dart'
    show appMusicAsrAudioProfile, resolveAppVideoSubtitleRecognizer;
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/media/video/subtitle/video_subtitle_model_ports.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_types.dart';
import 'package:fushi/src/media/video/subtitle/video_stream_subtitle_sink.dart';
import 'package:fushi/src/media/video/video_playback_remote.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

export 'package:fushi/src/media/video/subtitle/app_video_subtitle_types.dart';

/// 挑识别器（生产实现是 `asr_host.dart` 的 [resolveAppVideoSubtitleRecognizer]）。
typedef AppVideoSubtitleRecognizerResolver =
    Future<VideoSubtitleRecognizerChoice> Function({
      required VideoSubtitleSegmenterMode mode,
      MossBackendPreference mossBackend,
      VideoSubtitleLanguage language,
      AsrAudioProfile audioProfile,
    });

/// 音乐库歌词这次用哪种转录素材（生产实现是 `asr_host.dart` 的
/// [appMusicAsrAudioProfile]：默认 `song`，手机内存放不下人声分离时 `mixedAudio`）。
typedef AppMusicAsrAudioProfileResolver =
    Future<AsrAudioProfile> Function(VideoSubtitleLanguage language);

/// 按提供商建 AI 出口（生产实现 [AiChatTextCompleter]）。返回的 `close` 在任务结束
/// 时调用（释放 HTTP 连接）。`cancelled` 是这件工作的取消信号，交给客户端
/// （`AiChatClient(cancelled: …)`）：取消时在途的请求立刻放弃，不等它写完。
typedef AppVideoSubtitleCompleterFactory =
    ({AiTextCompleter completer, void Function() close}) Function(
      AiProviderConfig provider, {
      required Future<void> cancelled,
    });

/// 读视频时长（毫秒；读不出 null）。
typedef AppVideoSubtitleDurationProbe = Future<int?> Function(String videoPath);

/// 读视频的音轨（语言标签猜字幕语言用；读不出返回空表）。
typedef AppVideoSubtitleAudioTrackProbe =
    Future<List<AudioTrackFacts>> Function(String videoPath);

Future<List<AudioTrackFacts>> _defaultAudioTrackProbe(String videoPath) async =>
    (await probeVideoFacts(videoPath)).audioTracks;

/// 服务从设置里要的东西（生产实现读 `PreferencesRepository`，测试注入 fake）。
abstract interface class AppVideoSubtitleSettings {
  /// 「字幕校对」功能当前指派的提供商；null = 没指派 / AI 模块关闭。
  AiProviderConfig? get proofreadProvider;

  /// 云端转录和文本校对独立指派，不能互相代用。
  AiProviderConfig? get cloudTranscriptionProvider;

  /// 专名表生成时抓百科页用的站点（空 = 只用刮削数据）。
  List<WebKnowledgeSite> get webKnowledgeSites;

  /// 通用联网搜索（歌词补齐查网页用）；null / 没配全 = 只查 LRCLIB。
  WebSearchConfig? get webSearch;

  /// 音乐条目 [scope]（[AppVideoSubtitleTarget.settingScopes] 的一项）记住的「先分离
  /// 人声」；null = 没记过。
  bool? musicVocalSeparation(String scope);

  /// 记下条目 [scope] 的「先分离人声」。
  Future<void> setMusicVocalSeparation(String scope, bool on);
}

/// 生产实现：现读偏好仓（指派 / 站点改了下一次调用即生效）。
class PrefsVideoSubtitleSettings implements AppVideoSubtitleSettings {
  const PrefsVideoSubtitleSettings(this.prefs);

  final PreferencesRepository prefs;

  @override
  AiProviderConfig? get proofreadProvider =>
      prefs.resolveAiFeatureProvider(AiFeature.subtitleProofread);

  @override
  AiProviderConfig? get cloudTranscriptionProvider =>
      prefs.resolveAiFeatureProvider(AiFeature.cloudTranscription);

  @override
  List<WebKnowledgeSite> get webKnowledgeSites => prefs.aiWebKnowledgeSites;

  @override
  WebSearchConfig? get webSearch => prefs.aiWebSearch;

  @override
  bool? musicVocalSeparation(String scope) =>
      MusicPreferences(prefs).musicSubtitleVocalSeparation[scope];

  @override
  Future<void> setMusicVocalSeparation(String scope, bool on) =>
      MusicPreferences(prefs).setMusicSubtitleVocalSeparation(scope, on);
}

/// 视频库落点：产物按管线默认落点写（视频旁；原盘成员写进任务根下的 `disc_out`，见
/// [videoSubtitleDiscExportDir]），登记进 `video_books.subtitleSource`。
class VideoBookSubtitleSink implements AppSubtitleOutputSink {
  const VideoBookSubtitleSink(this.database);

  final FushiDatabase database;

  @override
  AppSubtitleTargetDomain get domain => AppSubtitleTargetDomain.video;

  /// null = 管线默认落点（[videoSubtitleDefaultExportDir]）。
  @override
  Directory? exportDirFor(String mediaPath) => null;

  @override
  bool get registersSkippedExisting => false;

  @override
  bool get usesStyleReference => true;

  @override
  VideoRemoteJobKind get mirrorKind => VideoRemoteJobKind.subtitleGenerate;

  @override
  String mirrorSubject(AppVideoSubtitleTarget target) =>
      target.bookUid ??
      (target.collectionId != null
          ? 'collection:${target.collectionId}'
          // 没入库的文件（[AppVideoSubtitleService.resolveFile]）：按目标自己的键。
          : target.key);

  /// 生产证据：这一集在库里登记的导入字幕（手动导入、Jimaku 下载、播放时图形字幕
  /// OCR 出的 SRT 都住在 app 文档目录里，扫视频目录扫不到）。
  @override
  Future<List<String>> extraEvidenceFiles(
    AppVideoSubtitleEpisode episode,
  ) async {
    final String? bookUid = episode.bookUid;
    if (bookUid == null) return const <String>[];
    final VideoBookRow? row = await database.getVideoBookByBookUid(bookUid);
    final String? path = localSubtitleFileOf(row?.subtitleSource);
    return path != null && SubtitleTrackFile(path).hasParseableExtension
        ? <String>[path]
        : const <String>[];
  }

  @override
  Future<List<String>> register(
    AppVideoSubtitleEpisode episode,
    VideoSubtitleEpisodeResult r,
  ) async {
    // 有按参考样式导出的 ASS 就登记它（颜色 / 位置才显示得出来）。
    final String? output = r.styledOutputPath ?? r.outputPath;
    final String? bookUid = episode.bookUid;
    if (output == null || bookUid == null || !episode.registersSubtitleSource) {
      return const <String>[];
    }
    final bool wrote = await _registerSubtitleSource(
      bookUid,
      output,
      replace: episode.replacesSubtitleSelection,
      supersedes: <String>{
        // 带样式的 ASS 取代同次导出的 SRT；
        if (r.styledOutputPath != null && r.outputPath != null) r.outputPath!,
        // 本轮删掉的旧 ASS（参考没了 / ASS 阶段失败 / 落点换了）：库里还选着
        // 它就切到本轮产物，不然播放器继续找一个已不存在的过期字幕。
        ...r.removedOutputPaths,
      },
    );
    return wrote ? <String>[bookUid] : const <String>[];
  }

  /// 条目还没有字幕选择（null / 空）时把 [output] 登记成它的外挂字幕。用户选过的
  /// 字幕与显式关闭（`off:` 哨兵）都不覆盖——除非 [replace]（视频页单集入口，见
  /// [AppVideoSubtitleEpisode.replacesSubtitleSelection]）。替换时连同库里缓存的旧
  /// 字幕 cue 一起清掉（与播放页选字幕同一事务写法）：单视频重进时先读 cue 缓存，
  /// 留着旧源的 cue，外挂档案解析失败时会把旧字幕当成新选择显示出来。返回是否写了。
  ///
  /// [supersedes]：被 [output] 取代的本管线产物——同次导出的 SRT（有带样式的 ASS
  /// 时），以及本轮删掉的旧 ASS。条目当前选的正是其中之一（上一次生成登记的）时，
  /// 换成 [output] 不算覆盖用户的选择。
  Future<bool> _registerSubtitleSource(
    String bookUid,
    String output, {
    bool replace = false,
    Set<String> supersedes = const <String>{},
  }) async {
    final VideoBookRow? row = await database.getVideoBookByBookUid(bookUid);
    if (row == null) return false;
    final StoredSubtitleSource? currentSource = row.subtitleSource;
    // 当前选的字幕文件在本机的路径；本机解析不了的仍是用户的选择（下面照样不覆盖）。
    final String? current = localSubtitleFileOf(currentSource);
    final VideoBookRepository repo = VideoBookRepository(database);
    if (replace || (current != null && supersedes.contains(current))) {
      if (current == output) return false;
      await repo.saveSubtitleSelection(
        bookUid: bookUid,
        subtitleSource: storedSubtitleSourceOf(output),
        cues: const <AudioCue>[],
      );
      return true;
    }
    if (currentSource != null) return false;
    await repo.updateSubtitleSource(bookUid, storedSubtitleSourceOf(output));
    return true;
  }
}

/// 一次生成的选项。
@immutable
class AppVideoSubtitleOptions {
  const AppVideoSubtitleOptions({
    this.proofread = false,
    this.cloudTranscription = false,
    this.segmenter = VideoSubtitleSegmenterMode.auto,
    this.mossBackend = MossBackendPreference.auto,
    this.regenerateGlossary = false,
    this.language = VideoSubtitleLanguage.japanese,
    this.frames = false,
    this.otherSubtitles = true,
    this.useGlossary = true,
    this.pinnedEvidence = const <String, List<SubtitleEvidenceTrack>>{},
    this.audioProfile,
  });

  final bool proofread;

  /// 按任务显式选择。默认不上传音频，不写入全局偏好。
  final bool cloudTranscription;

  /// 转录素材：生成面板按它查过 / 下过模型，任务就按它跑（两边判定之间内存变了也
  /// 不会跑成另一种、撞上没下的模型）。null = 开跑时由
  /// [AppVideoSubtitleService.asrAudioProfileFor] 定（ctl 等没有面板的入口）。
  final AsrAudioProfile? audioProfile;

  /// 画面参考：AI 校对时每批附上对应时刻的视频画面。只在 [proofread] 开着、且指派的
  /// 提供商能收图（`AiProviderConfig.acceptsImages`）时生效，否则照常纯文字校对。
  final bool frames;

  /// AI 校对对照视频已有的其它语言字幕（含 [pinnedEvidence]）/ 用本作专名表。
  final bool otherSubtitles;
  final bool useGlossary;

  /// 用户指定的参考字幕（视频路径 → 轨）：播放器里正对照着的其它语言字幕，时间轴已
  /// 按用户的调轴摆到视频时间上（`SubtitleEvidenceWithPinnedTracks`）。不进 [toJson]：
  /// 它是这一次运行的输入，不是可以回放的选项。
  final Map<String, List<SubtitleEvidenceTrack>> pinnedEvidence;
  final VideoSubtitleSegmenterMode segmenter;
  final MossBackendPreference mossBackend;
  final bool regenerateGlossary;

  /// 字幕语言（识别模型、AI 提示词、导出后缀 `<视频名>.<tag>.srt`）。
  final VideoSubtitleLanguage language;

  Map<String, Object?> toJson() => <String, Object?>{
    'proofread': proofread,
    if (cloudTranscription) 'cloudTranscription': true,
    'segmenter': segmenter.name,
    'mossBackend': mossBackend.name,
    'language': language.tag,
    if (regenerateGlossary) 'regenerateGlossary': true,
    if (frames) 'frames': true,
    if (!otherSubtitles) 'otherSubtitles': false,
    if (!useGlossary) 'glossary': false,
    if (audioProfile != null) 'audioProfile': audioProfile!.name,
  };
}

/// [start] 拒绝起任务的原因。
enum AppVideoSubtitleStartProblem {
  /// 已有任务在跑（[AppVideoSubtitleStartRefused.activeJob]）。
  busy,

  /// 选择云转录或 AI 校对却缺对应指派：一个请求都不发。
  noProvider,

  /// 目标里没有本机可处理的视频文件。
  noLocalEpisodes,

  /// 「只重跑写法统一」：还没有任何一集跑过校对。
  nothingToRerun,

  /// 同作品同语言的专名表正在单独重新生成（[AppVideoSubtitleService.regenerateGlossary]）：
  /// 它读整表、异步生成、整表写回，期间别的写方（校对任务的 S0、保存、再一次重新
  /// 生成）都会与它互相覆盖（HBK-AUDIT-039）。
  glossaryRegenerating,
}

class AppVideoSubtitleStartRefused implements Exception {
  const AppVideoSubtitleStartRefused(this.problem, {this.activeJob});

  final AppVideoSubtitleStartProblem problem;
  final AppVideoSubtitleJob? activeJob;

  @override
  String toString() => 'AppVideoSubtitleStartRefused(${problem.name})';
}

/// 任务状态。[running] 以外都是终态；[pausedAiFailure] / [glossaryInvalid] 是
/// 「停下等用户」：缓存都在，处理后对同一目标 [AppVideoSubtitleService.start] 即续。
enum AppVideoSubtitleJobStatus {
  running,
  succeeded,
  cancelled,
  pausedAiFailure,
  glossaryInvalid,
  failed,
}

/// 一集在任务里的进度。
class AppVideoSubtitleEpisodeProgress {
  AppVideoSubtitleEpisodeProgress(this.episode);

  final AppVideoSubtitleEpisode episode;

  /// 最近一次进度属于这一集时的阶段；null = 还没轮到。
  VideoSubtitleStage? stage;

  /// 管线的最终去向（任务成功后才有）。
  VideoSubtitleEpisodeResult? result;
}

/// 一次生成任务（UI 监听它重建；CLI 经 [mirror] 查看）。
class AppVideoSubtitleJob extends ChangeNotifier {
  AppVideoSubtitleJob._({
    required this.target,
    required this.options,
    required this.consistencyOnly,
  }) : episodes = <AppVideoSubtitleEpisodeProgress>[
         for (final AppVideoSubtitleEpisode e in target.episodes)
           AppVideoSubtitleEpisodeProgress(e),
       ];

  final AppVideoSubtitleTarget target;
  final AppVideoSubtitleOptions options;

  /// 「只重跑写法统一」（改了专名表之后）。
  final bool consistencyOnly;

  final List<AppVideoSubtitleEpisodeProgress> episodes;
  final SubtitleCancelSource _cancel = SubtitleCancelSource();
  final Completer<void> _done = Completer<void>();

  /// `video job` 能看到的镜像（CLI 的进度 / 取消都走它）。
  late final VideoRemoteJob mirror;

  AppVideoSubtitleJobStatus status = AppVideoSubtitleJobStatus.running;
  VideoSubtitleProgress? progress;
  VideoSubtitlePipelineResult? result;

  /// [AppVideoSubtitleJobStatus.pausedAiFailure] 的原因（脱敏短码）。
  SubtitleAiRequestFailure? aiFailure;

  /// [AppVideoSubtitleJobStatus.glossaryInvalid] 的详情（含候选表）。
  SubtitleGlossaryValidationFailure? glossaryFailure;

  /// [AppVideoSubtitleJobStatus.failed] 的原因（给人看的英文短句）。
  String? errorMessage;

  /// 想用 MOSS（auto）却没用上的原因；用了 MOSS 或选了滑窗为 null。
  VideoSubtitleMossProblem? mossProblem;

  /// 实际用的识别器 id（`drafts.<id>.json`）。
  String? recognizerId;

  /// 产物已登记的身份：视频是写进 `video_books.subtitleSource` 的条目，音乐是写了
  /// `asr` 歌词行的曲目（[AppSubtitleOutputSink.register] 的返回）。
  final List<String> registeredBookUids = <String>[];

  bool get isRunning => status == AppVideoSubtitleJobStatus.running;
  bool get cancelRequested => _cancel.isCancelled;
  Future<void> get done => _done.future;

  void cancel() {
    if (!isRunning) return;
    _cancel.cancel();
    notifyListeners();
  }

  /// 管线已过专名表阶段（S0 生成 / 保存完）：之后它不再写专名表。
  bool _glossarySettled = false;

  void _onProgress(VideoSubtitleProgress p) {
    if (!isRunning) return;
    progress = p;
    if (p.stage.index > VideoSubtitleStage.glossary.index ||
        (p.stage == VideoSubtitleStage.glossary && p.fraction >= 1)) {
      _glossarySettled = true;
    }
    final int? i = p.episodeIndex;
    if (i != null && i >= 0 && i < episodes.length) episodes[i].stage = p.stage;
    mirror.update(
      phase: p.stage.name,
      fraction: p.fraction,
      detail: i == null
          ? p.message
          : '${i + 1}/${episodes.length} ${episodes[i].episode.title}: ${p.message}',
    );
    notifyListeners();
  }

  void _finish(AppVideoSubtitleJobStatus next) {
    status = next;
    switch (next) {
      case AppVideoSubtitleJobStatus.succeeded:
        mirror.succeed(resultJson());
      case AppVideoSubtitleJobStatus.cancelled:
        mirror.fail('cancelled', 'cancelled');
      case AppVideoSubtitleJobStatus.pausedAiFailure:
        mirror.fail(
          'ai_failure',
          'paused: AI request failed (${aiFailure?.reason}); rerun to resume',
        );
      case AppVideoSubtitleJobStatus.glossaryInvalid:
        mirror.fail(
          'glossary_invalid',
          'glossary validation failed (${glossaryFailure?.problem.name}); '
              'edit it with video subtitle-glossary --set, then rerun',
        );
      case AppVideoSubtitleJobStatus.failed:
        mirror.fail('failed', errorMessage ?? 'failed');
      case AppVideoSubtitleJobStatus.running:
        break;
    }
    if (!_done.isCompleted) _done.complete();
    notifyListeners();
  }

  /// 给 CLI 的结果（成功时）。
  Map<String, Object?> resultJson() {
    final VideoSubtitlePipelineResult? r = result;
    return <String, Object?>{
      'target': target.describe,
      'workKey': target.work.workKey,
      'options': options.toJson(),
      if (recognizerId != null) 'recognizer': recognizerId,
      if (mossProblem != null) ...<String, Object?>{
        'mossUnavailableReason': mossProblem!.reason,
        if (mossProblem!.code != null)
          'mossUnavailableCode': mossProblem!.code!.name,
      },
      if (r != null) ...<String, Object?>{
        'episodes': <Map<String, Object?>>[
          for (final VideoSubtitleEpisodeResult e in r.episodes)
            <String, Object?>{
              'videoPath': e.videoPath,
              'status': e.status.name,
              if (e.outputPath != null) 'output': e.outputPath,
              if (e.reason != null) 'reason': e.reason,
              'cues': e.cueCount,
            },
        ],
        'usage': r.usage.toJson(),
        if (r.glossary != null) 'glossaryEntries': r.glossary!.entries.length,
        if (r.glossaryRegenerated) 'glossaryRegenerated': true,
      },
      if (target.unavailable.isNotEmpty)
        'unavailable': <Map<String, Object?>>[
          for (final AppVideoSubtitleUnavailable u in target.unavailable)
            <String, Object?>{
              if (u.bookUid != null) 'bookUid': u.bookUid,
              'title': u.title,
              'reason': u.reason.name,
            },
        ],
      if (registeredBookUids.isNotEmpty) 'registered': registeredBookUids,
    };
  }
}

/// 费用预估的依据。
enum AppVideoSubtitleEstimateBasis {
  /// 全部按已识别的字幕稿（缓存里有 `drafts.*.json`）。
  drafts,

  /// 至少一集还没识别：按时长粗估（每分钟 [kVideoSubtitleEstimateCuesPerMinute] 句）。
  duration,

  /// 没有要校对的集（都已完成或都跳过）。
  nothing,
}

/// 费用预估。
@immutable
class AppVideoSubtitleCostEstimate {
  const AppVideoSubtitleCostEstimate({
    required this.basis,
    required this.episodes,
    required this.cost,
    this.unknownDurationEpisodes = 0,
  });

  final AppVideoSubtitleEstimateBasis basis;

  /// 计入预估的集数。
  final int episodes;
  final SubtitleProofreadCostEstimate cost;

  /// 时长读不出、没计入的集数（预估偏低）。
  final int unknownDurationEpisodes;
}

/// 按时长粗估时每分钟的字幕句数与每句字数。标定：基准《sin 七つの大罪》
/// 约 5.5 小时 134 批（≈4000 句 → ≈12 句/分钟）；回复 87,068 字符扣掉每句约
/// 11 字的 `"<id>": "", ` 骨架，正文 ≈12 字/句。
const int kVideoSubtitleEstimateCuesPerMinute = 12;
const int kVideoSubtitleEstimateCharsPerCue = 12;

/// 视频字幕任务目录的根（`<数据根>/asr_jobs/video_subtitles`）。布局只在引擎的
/// [videoSubtitleJobsRootUnder] 写一次（host 任务与服务端 CLI 共用）。
Future<Directory> defaultVideoSubtitleJobsRoot() async =>
    videoSubtitleJobsRootUnder(await AppPaths.supportRootDirectory());

({AiTextCompleter completer, void Function() close}) _defaultCompleter(
  AiProviderConfig provider, {
  required Future<void> cancelled,
}) {
  final AiChatClient client = AiChatClient(
    feature: AiFeature.subtitleProofread,
    cancelled: cancelled,
  );
  return (
    completer: AiChatTextCompleter(client: client, provider: provider),
    close: client.close,
  );
}

/// Whisper 与设备端复用抽轨、暂停和带词时间的 SRT 回读流程。只共享输入音轨，
/// 不共享识别稿和下游缓存。只重跑写法统一时传 null，不因缺稿自动发起付费上传。
class _CloudSubtitleRecognizer extends SlidingWindowVideoSubtitleRecognizer {
  _CloudSubtitleRecognizer({
    required this.id,
    required VideoSubtitleLanguage language,
    required AiProviderConfig? provider,
  }) : super(
         language: language,
         serviceFactory: (AsrAudioProfile _) {
           if (provider == null) {
             throw VideoSubtitleRecognizeFailure(
               t.video_subtitle_ai_nothing_to_rerun,
             );
           }
           return buildCloudTranscriptionService(() => provider);
         },
       );

  @override
  final String id;

  static final RegExp recordedId = RegExp(
    '^cloud_whisper_$kSha256HexPattern\$',
  );
}

/// 管线识别稿按提供商、端点和模型分开；文件名和任务状态不含配置原文。
String cloudVideoSubtitleRecognizerId(AiProviderConfig provider) {
  final String key = jsonEncode(<String>[
    provider.id,
    provider.baseUrl.toString(),
    provider.model.trim(),
  ]);
  return 'cloud_whisper_${sha256.convert(utf8.encode(key))}';
}

Future<VideoSubtitleRecognizerChoice> _defaultResolver({
  required VideoSubtitleSegmenterMode mode,
  MossBackendPreference mossBackend = MossBackendPreference.auto,
  VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
  AsrAudioProfile audioProfile = AsrAudioProfile.mixedAudio,
}) => resolveAppVideoSubtitleRecognizer(
  mode: mode,
  mossBackend: mossBackend,
  language: language,
  audioProfile: audioProfile,
);

Future<AsrAudioProfile> _defaultMusicAudioProfile(
  VideoSubtitleLanguage language,
) => appMusicAsrAudioProfile(language.asrLanguage);

/// app 层视频字幕服务。
class AppVideoSubtitleService {
  AppVideoSubtitleService({
    required this.database,
    required this.settings,
    AppVideoSubtitleRecognizerResolver? recognizerResolver,
    AppMusicAsrAudioProfileResolver? musicAudioProfile,
    AppVideoSubtitleCompleterFactory? completerFactory,
    Future<Directory> Function()? jobsRoot,
    AppVideoSubtitleDurationProbe? probeDurationMs,
    AppVideoSubtitleAudioTrackProbe? probeAudioTracks,
    SubtitleGlossaryStore? glossaryStore,
    this.mossPort = const AppVideoSubtitleMossPort(),
    this.asrModelPort = const AppVideoSubtitleAsrModelPort(),
    VideoRemoteJobRegistry? jobRegistry,
    WebKnowledgeClient Function(List<WebKnowledgeSite> sites)? webKnowledge,
    SubtitleEvidenceSource? Function(AppVideoSubtitleTarget target)?
    evidenceSource,
    SubtitleLyricsFinder Function({WebSearchClient? webSearch})? lyricsFinder,
    SubtitleFrameSource? frameSource,
    SubtitleFrameSource? burnedInFrameSource,
    SubtitleFrameTextReader? burnedInOcr,
    int Function()? nowMs,
  }) : _evidenceSource = evidenceSource,
       _burnedInOcr = burnedInOcr,
       _burnedInFrameSource =
           burnedInFrameSource ?? ffmpegSubtitleFullFrameSource,
       _frameSource = frameSource ?? ffmpegSubtitleFrameSource,
       _lyricsFinder = lyricsFinder ?? buildSubtitleLyricsFinder,
       _resolveRecognizer = recognizerResolver ?? _defaultResolver,
       _musicAudioProfile = musicAudioProfile ?? _defaultMusicAudioProfile,
       _completerFactory = completerFactory ?? _defaultCompleter,
       _jobsRoot = jobsRoot ?? defaultVideoSubtitleJobsRoot,
       _probeDurationMs = probeDurationMs ?? probeVideoDurationMs,
       _probeAudioTracks = probeAudioTracks ?? _defaultAudioTrackProbe,
       glossaryStore = glossaryStore ?? SubtitleGlossaryDriftStore(database),
       _jobRegistry = jobRegistry ?? videoRemoteJobs,
       _webKnowledge =
           webKnowledge ??
           ((List<WebKnowledgeSite> sites) => WebKnowledgeClient(sites: sites)),
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  /// 进程级实例（按库实例缓存：Profile 切换换库时重建）。
  static AppVideoSubtitleService? _shared;

  /// UI / ctl 共用的实例：同一个库只建一次，任务表跨页面存活。
  static AppVideoSubtitleService shared({
    required FushiDatabase database,
    required AppVideoSubtitleSettings settings,
    SubtitleFrameTextReader? burnedInOcr,
  }) {
    final AppVideoSubtitleService? existing = _shared;
    if (existing != null && identical(existing.database, database)) {
      return existing;
    }
    return _shared = AppVideoSubtitleService(
      database: database,
      settings: settings,
      burnedInOcr: burnedInOcr,
    );
  }

  /// 测试替换进程级实例（null = 下次按库重建）。
  @visibleForTesting
  static void debugSetShared(AppVideoSubtitleService? service) =>
      _shared = service;

  final FushiDatabase database;
  final AppVideoSubtitleSettings settings;
  final SubtitleGlossaryStore glossaryStore;
  final VideoSubtitleMossPort mossPort;
  final VideoSubtitleAsrModelPort asrModelPort;
  final AppVideoSubtitleRecognizerResolver _resolveRecognizer;
  final AppMusicAsrAudioProfileResolver _musicAudioProfile;

  /// [target] 用哪种转录素材：视频恒为 `mixedAudio`；音乐库歌词按
  /// [separatesVocalsFor]——开着是 `song`（识别前做人声分离，伴奏下整句漏字的根因是
  /// 模型对唱腔 + 伴奏不出字；手机上内存放不下分离时退回 `mixedAudio`），关着直接
  /// `mixedAudio`（广播 / 讲座这类纯人声内容不必多跑数倍时间的分离）。生成面板按它
  /// 查 / 下模型，开跑按它挑识别器。
  ///
  /// [separateVocals] = 生成面板上此刻的开关（还没落进偏好也按它判）；null = 按记住的。
  Future<AsrAudioProfile> asrAudioProfileFor(
    AppVideoSubtitleTarget target,
    VideoSubtitleLanguage language, {
    bool? separateVocals,
  }) async => target.isMusic && (separateVocals ?? separatesVocalsFor(target))
      ? _musicAudioProfile(language)
      : AsrAudioProfile.mixedAudio;

  /// [target] 识别前要不要先分离人声（拍板 W_wrz-ZPU8）：只有音乐目标会分离；按
  /// [AppVideoSubtitleTarget.settingScopes] 由近到远取第一个记过的选择，都没记过默认
  /// 开（歌曲是音乐库的常态）。
  bool separatesVocalsFor(AppVideoSubtitleTarget target) {
    if (!target.isMusic) return false;
    for (final String scope in target.settingScopes) {
      final bool? on = settings.musicVocalSeparation(scope);
      if (on != null) return on;
    }
    return true;
  }

  /// 生成面板的「先分离人声」开关：记在 [target] 自己的身份（[AppVideoSubtitleTarget.key]）
  /// 上，下次打开同一条目、以及没单独记过的下级条目都沿用。
  Future<void> setSeparatesVocals(AppVideoSubtitleTarget target, bool on) =>
      settings.setMusicVocalSeparation(target.key, on);
  final AppVideoSubtitleCompleterFactory _completerFactory;
  final Future<Directory> Function() _jobsRoot;
  final AppVideoSubtitleDurationProbe _probeDurationMs;

  /// 费用预估用的时长缓存（按媒体路径；存进行中的探测，并发刷新共用一次）。面板每次
  /// 切开关 / 换语言都会重估，没识别过的集原先每次都串行跑一遍 ffprobe（BUG-4993）。
  /// 探测失败（null / 非正）不缓存，下次重探。
  final Map<String, Future<int?>> _estimateDurations = <String, Future<int?>>{};
  final AppVideoSubtitleAudioTrackProbe _probeAudioTracks;
  final VideoRemoteJobRegistry _jobRegistry;
  final WebKnowledgeClient Function(List<WebKnowledgeSite> sites) _webKnowledge;

  /// 证据来源（测试注入）；null = 生产实现 [_defaultEvidenceSource]。
  final SubtitleEvidenceSource? Function(AppVideoSubtitleTarget target)?
  _evidenceSource;

  /// 歌词补齐的查词后端装配（生产 [buildSubtitleLyricsFinder]：LRCLIB + 配了联网搜索时
  /// 的网页搜索）。每次运行按当时的「设置 › AI › 联网搜索」现建。
  final SubtitleLyricsFinder Function({WebSearchClient? webSearch})
  _lyricsFinder;
  final int Function() _nowMs;

  /// 画面参考的取帧（生产 [ffmpegSubtitleFrameSource]；测试注入假件）。
  final SubtitleFrameSource _frameSource;

  /// 读画面硬字幕的 OCR（生产 `AppBurnedInSubtitleOcr`，经 `appVideoSubtitleService` 装配；null = 不读）。
  final SubtitleFrameTextReader? _burnedInOcr;

  /// 读硬字幕的取帧（生产 [ffmpegSubtitleFullFrameSource]：原分辨率，小字不缩）。
  final SubtitleFrameSource _burnedInFrameSource;

  /// 这次运行会不会真的给 AI 发画面：开了画面参考，且指派的提供商开了图片输入。
  /// 面板据此显示「提供商没开图片输入」。
  bool get proofreadAcceptsImages =>
      _settings.proofreadProvider?.acceptsImages ?? false;

  /// 生产证据来源：媒体旁 / 内嵌字幕之外，再加落点在库里登记的人工字幕
  /// （[AppSubtitleOutputSink.extraEvidenceFiles]）。
  SubtitleEvidenceSource _defaultEvidenceSource(
    AppVideoSubtitleTarget target,
  ) => SubtitleEvidenceCollector(
    burnedIn: switch (_burnedInOcr) {
      null => null,
      final SubtitleFrameTextReader reader => SubtitleBurnedInReader(
        frames: _burnedInFrameSource,
        reader: reader,
      ),
    },
    extraSubtitleFiles: (String videoPath) async {
      final AppVideoSubtitleEpisode? episode = target.episodes
          .where((AppVideoSubtitleEpisode e) => e.videoPath == videoPath)
          .firstOrNull;
      if (episode == null) return const <String>[];
      return _sinkOf(target).extraEvidenceFiles(episode);
    },
  );

  late final VideoBookSubtitleSink _videoSink = VideoBookSubtitleSink(database);

  AppSubtitleOutputSink _sinkOf(AppVideoSubtitleTarget target) =>
      target.sink ?? _videoSink;

  AppVideoSubtitleSettings get _settings => settings;

  AppVideoSubtitleJob? _active;
  final Map<String, AppVideoSubtitleJob> _latestByTarget =
      <String, AppVideoSubtitleJob>{};

  /// 正在跑的任务（进程内至多一个）。
  AppVideoSubtitleJob? get activeJob => _active;

  /// 某目标最近一次任务（含已结束的），面板重开时据此恢复状态。
  AppVideoSubtitleJob? latestJobFor(AppVideoSubtitleTarget target) =>
      _latestByTarget[target.key];

  /// 「字幕校对」当前指派的提供商。
  AiProviderConfig? get proofreadProvider => _settings.proofreadProvider;

  // ── 目标解析 ────────────────────────────────────────────────────────────

  /// 一个视频条目（`video_books.book_uid`）：本体 + 播放列表各集。[videoPath] 非空
  /// 时只取这一集（视频页的当前集），[audioTrack] 是播放器当前音轨
  /// （[AppVideoSubtitleEpisode.audioTrack]）。
  Future<AppVideoSubtitleTarget> resolveBook(
    String bookUid, {
    String? videoPath,
    int? audioTrack,
  }) async {
    final VideoBookRow? row = await database.getVideoBookByBookUid(bookUid);
    if (row == null) throw AppVideoSubtitleTargetNotFound('book $bookUid');
    final List<AppVideoSubtitleEpisode> episodes = <AppVideoSubtitleEpisode>[];
    final List<AppVideoSubtitleUnavailable> unavailable =
        <AppVideoSubtitleUnavailable>[];
    await _collectEpisodes(
      row,
      episodes,
      unavailable,
      onlyPath: videoPath,
      audioTrack: videoPath == null ? null : audioTrack,
      replaceSelection: videoPath != null,
    );
    // 播放页的当前路径可能是重定位后的（盘符换了 / 数据根搬了），与库里记的写法
    // 对不上：本机读得到这一集的媒体就照样处理，只是不替这一行登记字幕选择（页面
    // 自己选）。
    if (videoPath != null &&
        episodes.isEmpty &&
        isLocalVideoFilePath(videoPath) &&
        await hasLocalMediaFile(videoPath)) {
      unavailable.clear();
      episodes.add(
        AppVideoSubtitleEpisode(
          bookUid: bookUid,
          videoPath: videoPath,
          title: row.title,
          registersSubtitleSource: false,
          contentLanguage: await declaredContentLanguage(
            database,
            MediaKind.video,
            row.bookUid,
            own: row.language,
          ),
          audioTrack: audioTrack,
        ),
      );
    }
    final SubtitleWorkContextLoader loader = SubtitleWorkContextLoader(
      database,
    );
    final SubtitleWorkContext work =
        await loader.forBook(bookUid) ??
        await loader.bindBook(
          _fallbackWork(
            title: row.title,
            videoPath: episodes.isEmpty
                ? rootRegistry.localPathOrEmpty(row.videoPath)
                : episodes.first.videoPath,
          ),
          bookUid,
        );
    return AppVideoSubtitleTarget(
      title: row.title,
      work: work,
      episodes: episodes,
      unavailable: unavailable,
      bookUid: bookUid,
    );
  }

  /// **没入库**的本机视频文件（直接打开的文件：`video_books` 里没有这一行）。
  ///
  /// 管线本身只要本机读得到媒体（[hasLocalMediaFile]：普通文件，或蓝光整卷 / 分集
  /// `.mpls`）：作品身份按「所在文件夹」兜底（[_fallbackWork]，作品名取文件夹名，原盘
  /// 取盘根，见 [subtitleWorkFolderOf]）——同一文件夹里的各集因此共用一份专名表与缓存，
  /// 与入库但没刮削的作品同一口径。产物照样按管线默认落点写；没有库条目可登记字幕选择
  /// （[AppVideoSubtitleEpisode.bookUid] 为 null，[VideoBookSubtitleSink.register] 不写库），
  /// 由打开它的页面在任务结束时自己选中。不是本机路径 / 本机读不到时抛
  /// [AppVideoSubtitleTargetNotFound]。
  ///
  /// [audioTrack]：播放器当前音轨（[AppVideoSubtitleEpisode.audioTrack]）。
  Future<AppVideoSubtitleTarget> resolveFile(
    String videoPath, {
    required String title,
    int? audioTrack,
  }) async {
    if (!isLocalVideoFilePath(videoPath) ||
        !await hasLocalMediaFile(videoPath)) {
      throw AppVideoSubtitleTargetNotFound('file $videoPath');
    }
    final String folderName = p.basename(subtitleWorkFolderOf(videoPath));
    return AppVideoSubtitleTarget(
      title: title,
      work: _fallbackWork(
        title: folderName.trim().isEmpty ? title : folderName,
        videoPath: videoPath,
      ),
      episodes: <AppVideoSubtitleEpisode>[
        AppVideoSubtitleEpisode(
          videoPath: videoPath,
          title: title,
          registersSubtitleSource: false,
          audioTrack: audioTrack,
        ),
      ],
      key: 'file:$videoPath',
    );
  }

  /// **非互联的在线流**（在线视频源、粘贴的流 / YouTube、音乐 MV、媒体服务器、云盘流）：
  /// [audioPath] 是已拉到本机的整集音频副本（`VideoStreamSubtitleAudioStager`），管线照
  /// 本机文件转写它。
  ///
  /// - 作品身份：[workTitle]（来源给的作品名，如在线源的合集名）优先，没有就用 [title]；
  ///   按作品名兜底（[fallbackSubtitleWorkKey] 不带文件夹），同一部作品的各集共用一份
  ///   专名表与缓存。
  /// - 产物落 [exportDir]（app 自有目录，流没有「媒体旁」），不写库；[remember] 把产物
  ///   记成这一集的字幕选择（远端按集的 prefs），登记后删掉音频副本（[VideoStreamSubtitleSink]）。
  /// - [frameSource]：AI 校对参考画面从播放中的流里抽（副本只有音频）。
  /// - [contentLanguage]：当前音轨的语言标签（副本是单轨，探测拿不到原流的标签）。
  ///
  /// 副本不在时抛 [AppVideoSubtitleTargetNotFound]。
  Future<AppVideoSubtitleTarget> resolveStream({
    required String audioPath,
    required String title,
    required String key,
    required Directory exportDir,
    String? workTitle,
    String? contentLanguage,
    Future<void> Function(String subtitlePath)? remember,
    SubtitleFrameSource? frameSource,
  }) async {
    if (!await File(audioPath).exists()) {
      throw AppVideoSubtitleTargetNotFound('stream audio $audioPath');
    }
    final String work = workTitle?.trim() ?? '';
    return AppVideoSubtitleTarget(
      title: title,
      work: _fallbackWork(title: work.isEmpty ? title : work, videoPath: null),
      episodes: <AppVideoSubtitleEpisode>[
        AppVideoSubtitleEpisode(
          videoPath: audioPath,
          title: title,
          registersSubtitleSource: false,
          contentLanguage: contentLanguage,
        ),
      ],
      sink: VideoStreamSubtitleSink(
        exportDir: exportDir,
        stagedAudio: <String>{audioPath},
        remember: remember,
      ),
      frameSource: frameSource,
      key: 'stream:$key',
    );
  }

  /// 播放页正在放的这一集：库里有这一行就按库解析（[resolveBook]），没有（直接打开的
  /// 文件）就按文件解析（[resolveFile]）——两种都走完整管线。[audioTrack] 是播放器
  /// 当前音轨：管线识别这条轨，与「仅本机转录」同口径。
  Future<AppVideoSubtitleTarget> resolvePlaying(
    String bookUid, {
    required String videoPath,
    required String title,
    int? audioTrack,
  }) async {
    try {
      return await resolveBook(
        bookUid,
        videoPath: videoPath,
        audioTrack: audioTrack,
      );
    } on AppVideoSubtitleTargetNotFound {
      return resolveFile(videoPath, title: title, audioTrack: audioTrack);
    }
  }

  /// 一个合集的全部视频成员（按合集顺序），[hides] 认下的（控制通道看不见的）除外。
  Future<AppVideoSubtitleTarget> resolveCollection(
    int collectionId, {
    bool Function(String bookUid)? hides,
  }) async {
    final MediaCollectionRow? collection = await database
        .getMediaCollectionById(collectionId);
    if (collection == null) {
      throw AppVideoSubtitleTargetNotFound('collection $collectionId');
    }
    final List<AppVideoSubtitleEpisode> episodes = <AppVideoSubtitleEpisode>[];
    final List<AppVideoSubtitleUnavailable> unavailable =
        <AppVideoSubtitleUnavailable>[];
    for (final VideoBookRow row in await database.getCollectionVideoBooks(
      collectionId,
    )) {
      if (hides?.call(row.bookUid) ?? false) continue;
      await _collectEpisodes(row, episodes, unavailable);
    }
    final SubtitleWorkContext work =
        await SubtitleWorkContextLoader(database).forCollection(collectionId) ??
        _fallbackWork(
          title: collection.name,
          videoPath: episodes.isEmpty ? null : episodes.first.videoPath,
        );
    return AppVideoSubtitleTarget(
      title: collection.name,
      work: work,
      episodes: episodes,
      unavailable: unavailable,
      collectionId: collectionId,
    );
  }

  /// 视频文件存在性一律 async 判：视频常在网络盘（rclone / SMB）上，这条服务跑在
  /// UI isolate，同步 stat 冷目录要数秒、整个界面一起冻结（BUG-3756）。
  Future<void> _collectEpisodes(
    VideoBookRow row,
    List<AppVideoSubtitleEpisode> out,
    List<AppVideoSubtitleUnavailable> unavailable, {
    String? onlyPath,
    int? audioTrack,
    bool replaceSelection = false,
  }) async {
    final List<String> candidates = _pipelineMediaCandidates(row);
    if (candidates.isEmpty) {
      unavailable.add(
        AppVideoSubtitleUnavailable(
          bookUid: row.bookUid,
          title: row.title,
          reason:
              isLocalVideoFilePath(rootRegistry.localPathOrEmpty(row.videoPath))
              ? AppVideoSubtitleUnavailableReason.missingFile
              : AppVideoSubtitleUnavailableReason.remote,
        ),
      );
      return;
    }
    final bool playlist = candidates.length > 1;
    // 原盘会话正放着多角度 title 的第 N 个角度时，页面给的是角度成员路径
    // （蓝光 `00001.a2.mpls` / DVD `TITLE_03.a2.dvdtitle`，见 `disc_angle.dart`）：库身份
    // 仍是不带角度的那一行，媒体按该角度读——这一集照常登记到这一行，管线抽的是正在播
    // 的角度。
    final DiscAngleRef? angle = onlyPath == null
        ? null
        : parseDiscAnglePath(onlyPath);
    final String? onlyMember = angle?.memberPath ?? onlyPath;
    for (final String path in candidates) {
      if (onlyMember != null && !p.equals(path, onlyMember)) continue;
      final String mediaPath = angle == null
          ? path
          : discAnglePath(path, angle.angleIndex);
      // 「本机能不能读到这一集的媒体」（video_member_file.dart 第 2 种问法）：蓝光分集
      // 是虚拟路径，裸 `File.exists` 判不了；本地 `.strm` 是文件却没有媒体字节。
      if (!await hasLocalMediaFile(mediaPath)) {
        unavailable.add(
          AppVideoSubtitleUnavailable(
            bookUid: row.bookUid,
            title: playlist ? p.basenameWithoutExtension(path) : row.title,
            // 原盘成员（DVD title 也是「没有单文件媒体字节」的虚拟路径）读不到就是盘
            // 不在了，不是远端。
            reason: lacksLocalMediaFile(path) && !isDiscMemberPath(path)
                ? AppVideoSubtitleUnavailableReason.remote
                : AppVideoSubtitleUnavailableReason.missingFile,
          ),
        );
        continue;
      }
      out.add(
        AppVideoSubtitleEpisode(
          bookUid: row.bookUid,
          videoPath: mediaPath,
          title: playlist ? p.basenameWithoutExtension(path) : row.title,
          registersSubtitleSource:
              p.equals(path, rootRegistry.localPathOrEmpty(row.videoPath)) &&
              !playlist,
          replacesSubtitleSelection: replaceSelection,
          contentLanguage: await declaredContentLanguage(
            database,
            MediaKind.video,
            row.bookUid,
            own: row.language,
          ),
          audioTrack: audioTrack,
        ),
      );
    }
  }

  /// 一行视频里管线要处理的媒体（按库里的顺序）：本机原始文件（[localVideoFileCandidates]）
  /// 加上原盘成员（蓝光整卷 / 分集 `.mpls`、DVD title）。后者不算「可删除的原始文件」
  /// （删除护栏把它排除在外，删它等于拆盘），但它就是这一条的媒体：ffmpeg 经
  /// `BlurayFfmpegBackend` 按播放列表的片段与 IN/OUT 读、经 `DvdFfmpegBackend` 按 DVD
  /// title 读（`dvdvideo` demuxer），抽音频、探测、取帧与普通文件同一条路。
  static List<String> _pipelineMediaCandidates(VideoBookRow row) {
    final Set<String> files = <String>{
      for (final String path in localVideoFileCandidates(
        videoPath: rootRegistry.localPathOrEmpty(row.videoPath),
        playlistJson: row.playlistJson,
      ))
        platformPathKey(path),
    };
    final Set<String> seen = <String>{};
    final List<String> out = <String>[];
    for (final String raw in <String>[
      rootRegistry.localPathOrEmpty(row.videoPath),
      ...playlistEntryPaths(row.playlistJson),
    ]) {
      final String path = raw.trim();
      if (!isLocalVideoFilePath(path)) continue;
      final bool media =
          isDiscMemberPath(path) || files.contains(platformPathKey(path));
      if (media && seen.add(platformPathKey(path))) out.add(path);
    }
    return out;
  }

  SubtitleWorkContext _fallbackWork({
    required String title,
    required String? videoPath,
  }) => SubtitleWorkContext(
    workKey: fallbackSubtitleWorkKey(
      folderPath: videoPath == null ? null : subtitleWorkFolderOf(videoPath),
      title: title.trim().isEmpty ? 'untitled' : title,
    ),
    title: title,
  );

  // ── 字幕语言 ────────────────────────────────────────────────────────────

  /// 面板语言选择的初值与来由（[resolveVideoSubtitleLanguage]：各集内容语言 →
  /// 第一集的明确音轨标签 → 刮削原语言 → 日语）。内容语言已能定时不探测音轨；
  /// 探测失败只当没有音轨标签。
  Future<VideoSubtitleLanguageGuess> guessLanguage(
    AppVideoSubtitleTarget target,
  ) async {
    final List<String?> contentLanguages = <String?>[
      for (final AppVideoSubtitleEpisode e in target.episodes)
        e.contentLanguage,
    ];
    List<AudioTrackFacts> tracks = const <AudioTrackFacts>[];
    if (videoSubtitleLanguageForContent(contentLanguages) == null &&
        target.episodes.isNotEmpty) {
      try {
        tracks = await _probeAudioTracks(target.episodes.first.videoPath);
      } catch (error, stack) {
        ErrorLogService.instance.log(
          'video.subtitleLanguageGuess',
          error,
          stack,
        );
      }
    }
    return resolveVideoSubtitleLanguage(
      contentLanguages: contentLanguages,
      audioTracks: tracks,
      originalLanguage: target.work.originalLanguage,
    );
  }

  // ── 识别模型 / MOSS ─────────────────────────────────────────────────────

  /// 按 [mode] / [mossBackend] 预先挑一次识别器（面板显示「MOSS 为什么用不上」）。
  /// 返回 null 原因 = 会用 MOSS 或选了滑窗；显式选 MOSS 而不可用时返回原因。
  Future<VideoSubtitleMossProblem?> previewMossProblem({
    required VideoSubtitleSegmenterMode mode,
    required MossBackendPreference mossBackend,
  }) async {
    if (mode == VideoSubtitleSegmenterMode.window) return null;
    try {
      final VideoSubtitleRecognizerChoice choice = await _resolveRecognizer(
        mode: mode,
        mossBackend: mossBackend,
      );
      final String? reason = choice.mossUnavailableReason;
      return reason == null
          ? null
          : VideoSubtitleMossProblem(
              code: choice.mossUnavailableCode,
              reason: reason,
            );
    } on VideoSubtitleRecognizeFailure catch (failure) {
      return VideoSubtitleMossProblem(reason: failure.message);
    }
  }

  // ── 专名表 ──────────────────────────────────────────────────────────────

  /// [language] 的专名表（普通话与日语各一张，见 [VideoSubtitleLanguage.glossaryKey]）。
  Future<SubtitleGlossary?> loadGlossary(
    SubtitleWorkContext work, {
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
  }) => glossaryStore.load(language.glossaryKey(work.effectiveGlossaryKey));

  /// 给 [target] 改选专名表（反馈 6nGZMKyxke）：合集目标记合集的选择，单集目标记单集
  /// 自己的；[glossaryKey] null = 清掉（合集跟作品走、单集继承合集）。返回带上新选择的
  /// 目标，下一次任务用它；正在跑的任务拿着开跑时的目标，不受影响。
  Future<AppVideoSubtitleTarget> selectGlossary(
    AppVideoSubtitleTarget target,
    String? glossaryKey,
  ) async {
    final SubtitleWorkContextLoader loader = SubtitleWorkContextLoader(
      database,
    );
    final int? collectionId = target.collectionId;
    if (collectionId != null) {
      await setSubtitleCollectionGlossary(database, collectionId, glossaryKey);
      return target.withWork(
        await loader.bindCollection(target.work, collectionId),
      );
    }
    final String bookUid = target.bookUid!;
    await setSubtitleBookGlossary(database, bookUid, glossaryKey);
    return target.withWork(await loader.bindBook(target.work, bookUid));
  }

  /// 正在跑、而且还会写 [work] 的 [language] 专名表的任务（开了校对、S0 还没完成）；
  /// 没有为 null。
  ///
  /// BUG-5008：S0 在开跑时读进旧表、生成完整表写回。这期间用户在编辑页保存 / 重新
  /// 生成的表会被 S0 的写回整个盖掉（新条目与 `userEdited` 标记都丢）。S0 完成之后
  /// 管线只用内存里的表，不再写，编辑照常。
  AppVideoSubtitleJob? glossaryWriterFor(
    SubtitleWorkContext work, {
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
  }) {
    final AppVideoSubtitleJob? active = _active;
    if (active == null ||
        !active.isRunning ||
        !active.options.proofread ||
        !active.options.useGlossary ||
        active._glossarySettled ||
        active.options.language != language ||
        active.target.work.glossaryKeys
            .intersection(work.glossaryKeys)
            .isEmpty) {
      return null;
    }
    return active;
  }

  void _refuseWhileGlossaryWriter(
    SubtitleWorkContext work,
    VideoSubtitleLanguage language,
  ) {
    final AppVideoSubtitleJob? writer = glossaryWriterFor(
      work,
      language: language,
    );
    if (writer != null) {
      throw AppVideoSubtitleStartRefused(
        AppVideoSubtitleStartProblem.busy,
        activeJob: writer,
      );
    }
    if (isGlossaryRegenerating(work, language: language)) {
      throw const AppVideoSubtitleStartRefused(
        AppVideoSubtitleStartProblem.glossaryRegenerating,
      );
    }
  }

  /// 正在单独重新生成的专名表（[regenerateGlossary] 在飞期间登记的 glossaryKey）。
  ///
  /// HBK-AUDIT-039：专名表的写方有三种——校对任务的 S0（[glossaryWriterFor]）、
  /// [saveGlossary]、[regenerateGlossary]。S0 与重新生成都是「读整表 → 异步生成
  /// → 整表写回」，与任何别的写方同时在飞，后写的就把先写的整张盖掉。所以同一张表同时
  /// 只许一个写方：[regenerateGlossary] 在第一个 await 之前登记、结束（含失败 /
  /// 取消）时注销；[_launch]、[saveGlossary]、[regenerateGlossary] 进来时都先查
  /// 两种在飞写方（Dart 单线程，查与登记之间没有 await，不会两边都放行）。
  final Set<String> _regeneratingGlossaries = <String>{};

  /// [work] 的 [language] 专名表是否正在单独重新生成（[regenerateGlossary]）。
  bool isGlossaryRegenerating(
    SubtitleWorkContext work, {
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
  }) => work.glossaryKeys.any(
    (String key) => _regeneratingGlossaries.contains(language.glossaryKey(key)),
  );

  /// 保存用户编辑后的表。与 [previous] 不同（新增 / 改过）的条目标 `userEdited`，
  /// 重新生成时原样保留；`userEditedAt` 记本次时刻。
  ///
  /// 指纹：沿用原表的；原表不存在（手填 / 改的是校验没过的候选表）时取当前资料的
  /// 指纹——用户认可的表在资料变化前一直被复用，不会下一次运行就被 AI 重新生成盖掉。
  ///
  /// 同作品同语言的生成任务还没过 S0（[glossaryWriterFor]）时抛
  /// [AppVideoSubtitleStartRefused]（[AppVideoSubtitleStartProblem.busy]），正在单独
  /// 重新生成时抛 [AppVideoSubtitleStartProblem.glossaryRegenerating]，都不写。
  Future<SubtitleGlossary> saveGlossary(
    SubtitleWorkContext work,
    List<SubtitleGlossaryEntry> entries, {
    SubtitleGlossary? previous,
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
  }) async {
    // 生成任务的 S0 还会写这张表：现在存会被它盖掉（[glossaryWriterFor]）。
    _refuseWhileGlossaryWriter(work, language);
    final Map<String, SubtitleGlossaryEntry> before =
        <String, SubtitleGlossaryEntry>{
          for (final SubtitleGlossaryEntry e
              in previous?.entries ?? const <SubtitleGlossaryEntry>[])
            e.ja: e,
        };
    final List<SubtitleGlossaryEntry> marked = <SubtitleGlossaryEntry>[
      for (final SubtitleGlossaryEntry e in entries)
        if (e.ja.trim().isNotEmpty)
          _sameEntry(before[e.ja.trim()], e)
              ? e
              : e.copyWith(ja: e.ja.trim(), userEdited: true),
    ];
    final String fingerprint = (previous?.sourceFingerprint.isNotEmpty ?? false)
        ? previous!.sourceFingerprint
        : subtitleGlossaryFingerprint(
            work,
            webSiteIds: <String>[
              for (final WebKnowledgeSite s in _settings.webKnowledgeSites)
                s.id,
            ],
          );
    final SubtitleGlossary saved = SubtitleGlossary(
      entries: marked,
      sourceFingerprint: fingerprint,
      generatedAt: previous?.generatedAt,
      userEditedAt: _nowMs(),
    );
    await glossaryStore.save(
      language.glossaryKey(work.effectiveGlossaryKey),
      saved,
    );
    return saved;
  }

  /// 按执行时的作品键找原表，不因文件换合集而跟到另一部作品。只恢复用户
  /// 编辑拥有的 entries / userEditedAt，保留资料指纹和生成时刻。
  ///
  /// 操作记录里的表是给外部看的那一份，换词表里的词是占位标记，在这里还原；对应的词条
  /// 已经删掉时认不出原词，不撤销。
  Future<bool> restoreGlossaryIfCurrent({
    required String workKey,
    required VideoSubtitleLanguage language,
    required SubtitleGlossary expected,
    required SubtitleGlossary previous,
  }) async {
    final SettingMap settings = await SettingMap.load();
    final SubtitleGlossary written;
    final SubtitleGlossary old;
    try {
      written = _unmasked(expected, settings);
      old = _unmasked(previous, settings);
    } on FormatException {
      return false;
    }
    return _restoreGlossary(
      workKey: workKey,
      language: language,
      expected: written,
      previous: old,
    );
  }

  static SubtitleGlossary _unmasked(
    SubtitleGlossary glossary,
    SettingMap settings,
  ) => SubtitleGlossary.fromJson(
    settings.restoreJson(
          glossary.toJson(),
          maskedSource: settings.tokens.values.join(' '),
          original: true,
        )!
        as Map<String, Object?>,
  );

  Future<bool> _restoreGlossary({
    required String workKey,
    required VideoSubtitleLanguage language,
    required SubtitleGlossary expected,
    required SubtitleGlossary previous,
  }) => database.transaction(() async {
    final String key = language.glossaryKey(workKey);
    final SubtitleGlossary? current = await glossaryStore.load(key);
    if (current == null ||
        current.userEditedAt != expected.userEditedAt ||
        current.entries.length != expected.entries.length) {
      return false;
    }
    for (int i = 0; i < current.entries.length; i++) {
      if (!_sameEntry(current.entries[i], expected.entries[i])) return false;
    }
    final SubtitleWorkContext work = SubtitleWorkContext(
      workKey: workKey,
      title: '',
    );
    if (glossaryWriterFor(work, language: language) != null ||
        isGlossaryRegenerating(work, language: language)) {
      return false;
    }
    await glossaryStore.save(
      key,
      SubtitleGlossary(
        entries: previous.entries,
        sourceFingerprint: current.sourceFingerprint,
        generatedAt: current.generatedAt,
        userEditedAt: previous.userEditedAt,
      ),
    );
    return true;
  });

  static bool _sameEntry(SubtitleGlossaryEntry? a, SubtitleGlossaryEntry b) =>
      a != null &&
      a.ja == b.ja &&
      a.reading == b.reading &&
      a.kind == b.kind &&
      a.note == b.note &&
      a.userEdited == b.userEdited &&
      listEquals(a.misrecognitions, b.misrecognitions);

  /// 只重新生成专名表（编辑页「重新生成」）：ASR 文本取已识别的字幕稿（没有就只凭
  /// 资料）。用户编辑过的条目保留。没指派提供商、同作品同语言的生成任务还没过
  /// S0（[glossaryWriterFor]）、或这张表已经在重新生成时抛
  /// [AppVideoSubtitleStartRefused]。在飞期间登记为这张表的写方
  /// （[_regeneratingGlossaries]），别的写方进不来。
  Future<SubtitleGlossary> regenerateGlossary(
    AppVideoSubtitleTarget target, {
    SubtitleCancelToken cancel = const SubtitleNeverCancel(),
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
  }) async {
    final AiProviderConfig? provider = _settings.proofreadProvider;
    if (provider == null) {
      throw const AppVideoSubtitleStartRefused(
        AppVideoSubtitleStartProblem.noProvider,
      );
    }
    _refuseWhileGlossaryWriter(target.work, language);
    final String glossaryKey = language.glossaryKey(
      target.work.effectiveGlossaryKey,
    );
    // 查完立即登记（中间没有 await）：之后的读整表 / 生成 / 写回都在锁内。
    _regeneratingGlossaries.add(glossaryKey);
    ({AiTextCompleter completer, void Function() close})? ai;
    WebKnowledgeClient? web;
    try {
      ai = _completerFactory(provider, cancelled: cancel.whenCancelled);
      final List<WebKnowledgeSite> sites = _settings.webKnowledgeSites;
      web = sites.isEmpty ? null : _webKnowledge(sites);
      final Directory root = await _jobsRoot();
      final List<List<String>> texts = <List<String>>[
        for (final AppVideoSubtitleEpisode e in target.episodes)
          if (_cachedDrafts(root, e.videoPath, language)
              case final List<SubtitleDraftCue> drafts)
            <String>[for (final SubtitleDraftCue c in drafts) c.text],
      ];
      final SubtitleGlossaryBuildResult built =
          await SubtitleGlossaryBuilder(
            completer: ai.completer,
            webKnowledge: web,
            language: language,
          ).build(
            context: target.work,
            episodeTexts: texts,
            existing: await glossaryStore.load(glossaryKey),
            force: true,
            cancel: cancel,
          );
      await glossaryStore.save(glossaryKey, built.glossary);
      return built.glossary;
    } finally {
      _regeneratingGlossaries.remove(glossaryKey);
      ai?.close();
      web?.close();
    }
  }

  /// 专名表给外部 AI 用时要的资料与程序校验（S0 内置生成时发给提供商、并在本机判的同一
  /// 份）：刮削资料、识别稿抽样，以及对 [entries] 的矛盾与「听到 / 没听到的人名」。还没
  /// 识别过的集没有稿子可比，`identity` 就只有资料。
  Future<SubtitleGlossaryReview> reviewGlossary(
    AppVideoSubtitleTarget target,
    List<SubtitleGlossaryEntry> entries, {
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
  }) async {
    final Directory root = await _jobsRoot();
    final List<List<String>> texts = <List<String>>[
      for (final AppVideoSubtitleEpisode e in target.episodes)
        if (_cachedDrafts(root, e.videoPath, language)
            case final List<SubtitleDraftCue> drafts)
          <String>[for (final SubtitleDraftCue c in drafts) c.text],
    ];
    return reviewSubtitleGlossary(
      context: target.work,
      entries: entries,
      episodeTexts: texts,
      language: language,
    );
  }

  // ── 字幕稿（外部 AI 读写）───────────────────────────────────────────────

  Future<void> _transcriptGate = Future<void>.value();

  /// 写字幕稿的互斥区。生成任务开跑前也从这里过一次：先进来的写回先写完，任务才开始读
  /// 缓存；任务一旦登记，后来的写回在区内查 [isGeneratingTranscript] 就会看到它。
  Future<T> exclusiveTranscript<T>(Future<T> Function() body) {
    final Future<void> previous = _transcriptGate;
    final Completer<void> done = Completer<void>();
    _transcriptGate = done.future;
    return previous.then((_) => body()).whenComplete(done.complete);
  }

  /// 有没有正在跑、会重写 [videoPath] 这一集 [language] 字幕稿的任务。
  bool isGeneratingTranscript(
    String videoPath,
    VideoSubtitleLanguage language,
  ) {
    final AppVideoSubtitleJob? active = _active;
    return active != null &&
        active.isRunning &&
        active.options.language == language &&
        active.target.videoPaths.contains(videoPath);
  }

  /// [videoPath] 这一集的字幕稿；没生成过返回 null。
  Future<VideoSubtitleTranscript?> openTranscript(
    String videoPath,
    VideoSubtitleLanguage language,
  ) async {
    final Directory jobsRoot = await _jobsRoot();
    return VideoSubtitleTranscript.open(
      Directory(
        p.join(jobsRoot.path, videoSubtitleJobIdFor(videoPath, language)),
      ),
      language,
      outputs: videoSubtitleDefaultOutputPaths(
        jobsRoot,
        videoPath,
        language.tag,
      ),
    );
  }

  /// 库里这一条选着 [paths] 之一时清掉它缓存的 cue：文件换了字，重进播放页要重新解析。
  Future<void> forgetCachedSubtitleCues(
    String bookUid,
    List<String> paths,
  ) async {
    final VideoBookRow? row = await database.getVideoBookByBookUid(bookUid);
    final StoredSubtitleSource? source = row?.subtitleSource;
    final String? current = localSubtitleFileOf(source);
    if (current == null || !paths.any((String e) => p.equals(e, current))) {
      return;
    }
    await VideoBookRepository(database).saveSubtitleSelection(
      bookUid: bookUid,
      subtitleSource: source,
      cues: const <AudioCue>[],
    );
  }

  // ── 费用预估 ────────────────────────────────────────────────────────────

  /// 预估 S3 校对的 token（S0 / S4 量级远小于 S3，不计）。已完成（`final.json`）
  /// 与整季里已有字幕的集不计；识别过的集按字幕稿逐批重建提示词，没识别的按时长
  /// 粗估（时长按路径缓存，见 [_estimateDurationMs]）。
  Future<AppVideoSubtitleCostEstimate> estimateCost(
    AppVideoSubtitleTarget target, {
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
    bool frames = false,
    bool useGlossary = true,
  }) async {
    final Directory root = await _jobsRoot();
    final List<List<SubtitleDraftCue>> lists = <List<SubtitleDraftCue>>[];
    bool anyByDuration = false;
    int unknown = 0;
    for (final AppVideoSubtitleEpisode e in target.episodes) {
      // 视频旁的字幕在网络盘上时同步 stat 会冻结 UI isolate（BUG-3756）。
      if (target.wholeSeason &&
          await File(
            _subtitlePathUnder(root, target, e.videoPath, language),
          ).exists()) {
        continue;
      }
      final Directory dir = Directory(
        p.join(root.path, videoSubtitleJobIdFor(e.videoPath, language)),
      );
      if (File(
        p.join(dir.path, VideoSubtitleJobFiles.finalCues),
      ).existsSync()) {
        continue;
      }
      final List<SubtitleDraftCue>? drafts = _cachedDrafts(
        root,
        e.videoPath,
        language,
      );
      if (drafts != null) {
        lists.add(drafts);
        continue;
      }
      final int? durationMs = await _estimateDurationMs(e.videoPath);
      if (durationMs == null || durationMs <= 0) {
        unknown++;
        continue;
      }
      anyByDuration = true;
      final int cues =
          (durationMs / 60000 * kVideoSubtitleEstimateCuesPerMinute).ceil();
      final String text = '人' * kVideoSubtitleEstimateCharsPerCue;
      // 按真实语速摆时间：画面参考的张数是按行的时刻算的（一批 30 句跨多久）。
      final int stepMs = (60000 / kVideoSubtitleEstimateCuesPerMinute).round();
      lists.add(<SubtitleDraftCue>[
        for (int i = 0; i < cues; i++)
          SubtitleDraftCue(
            startMs: i * stepMs,
            endMs: i * stepMs + stepMs * 9 ~/ 10,
            text: text,
          ),
      ]);
    }
    final SubtitleGlossary? glossary = useGlossary
        ? await glossaryStore.load(
            language.glossaryKey(target.work.effectiveGlossaryKey),
          )
        : null;
    return AppVideoSubtitleCostEstimate(
      basis: lists.isEmpty
          ? AppVideoSubtitleEstimateBasis.nothing
          : anyByDuration
          ? AppVideoSubtitleEstimateBasis.duration
          : AppVideoSubtitleEstimateBasis.drafts,
      episodes: lists.length,
      unknownDurationEpisodes: unknown,
      cost: estimateSubtitleProofreadCost(
        episodes: lists,
        title: language.workTitle(target.work),
        glossary: glossary == null || glossary.isEmpty ? null : glossary,
        language: language,
        // 提供商收不了图时不会发画面，预估也不算。
        frames: frames && proofreadAcceptsImages,
      ),
    );
  }

  /// [videoPath] 的时长：命中缓存不再探测；探测失败不进缓存。
  Future<int?> _estimateDurationMs(String videoPath) async {
    final Future<int?> probe = _estimateDurations.putIfAbsent(
      videoPath,
      () => _probeDurationMs(videoPath),
    );
    final int? durationMs = await probe;
    if ((durationMs == null || durationMs <= 0) &&
        identical(_estimateDurations[videoPath], probe)) {
      _estimateDurations.remove(videoPath);
    }
    return durationMs;
  }

  /// 一集的目标字幕路径（`<导出目录>/<媒体名>.<语言>.srt`，导出目录见
  /// [AppSubtitleOutputSink.exportDirFor]，null 时是管线默认落点
  /// [videoSubtitleDefaultExportDir]——原盘成员在任务根下）：与管线 `subtitlePathFor`
  /// 同一口径。
  Future<String> subtitlePathFor(
    AppVideoSubtitleTarget target,
    String mediaPath, [
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
  ]) async =>
      _subtitlePathUnder(await _jobsRoot(), target, mediaPath, language);

  String _subtitlePathUnder(
    Directory jobsRoot,
    AppVideoSubtitleTarget target,
    String mediaPath,
    VideoSubtitleLanguage language,
  ) => p.join(
    _sinkOf(target).exportDirFor(mediaPath)?.path ??
        videoSubtitleDefaultExportDir(jobsRoot, mediaPath),
    '${p.basenameWithoutExtension(mediaPath)}.${language.tag}.srt',
  );

  /// 批量目标里已有 [language] 导出字幕、管线会跳过的集（面板显示「跳过 N 集」）。非
  /// 批量目标返回空集。存在性一律 async 判（字幕可能在网络盘上，BUG-3756）。
  Future<Set<String>> existingSubtitleEpisodes(
    AppVideoSubtitleTarget target, {
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
  }) async {
    if (!target.wholeSeason) return const <String>{};
    final Directory root = await _jobsRoot();
    return <String>{
      for (final AppVideoSubtitleEpisode e in target.episodes)
        if (await File(
          _subtitlePathUnder(root, target, e.videoPath, language),
        ).exists())
          e.videoPath,
    };
  }

  /// 任务目录里任一识别器的字幕稿（先按 `state.json` 记的识别器，再按文件名找）。
  List<SubtitleDraftCue>? _cachedDrafts(
    Directory root,
    String videoPath,
    VideoSubtitleLanguage language,
  ) {
    final Directory dir = Directory(
      p.join(root.path, videoSubtitleJobIdFor(videoPath, language)),
    );
    if (!dir.existsSync()) return null;
    final List<File> files = <File>[
      for (final FileSystemEntity f in dir.listSync())
        if (f is File &&
            p.basename(f.path).startsWith('drafts.') &&
            f.path.endsWith('.json'))
          f,
    ];
    for (final File f in files) {
      try {
        return decodeSubtitleDraftCues(f.readAsStringSync());
      } on FormatException {
        continue;
      }
    }
    return null;
  }

  // ── 任务 ────────────────────────────────────────────────────────────────

  /// 起一个生成任务并立即返回（[AppVideoSubtitleJob.done] 等结束）。同一目标上次
  /// 停下（AI 失败 / 专名表校验 / 取消）时再调就是「继续」：管线从缓存续跑。
  AppVideoSubtitleJob start(
    AppVideoSubtitleTarget target,
    AppVideoSubtitleOptions options,
  ) => _launch(target, options, consistencyOnly: false);

  /// 改了专名表后「只重跑写法统一」：对已经跑过校对的集删掉 S4 及之后的产物，再按
  /// 原识别器（以免重新识别）跑一次。一集都没校对过抛
  /// [AppVideoSubtitleStartProblem.nothingToRerun]。
  Future<AppVideoSubtitleJob> startConsistencyRerun(
    AppVideoSubtitleTarget target, {
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
  }) async {
    final Directory root = await _jobsRoot();
    final bool anyProofread = target.episodes.any(
      (AppVideoSubtitleEpisode e) => Directory(
        p.join(
          root.path,
          videoSubtitleJobIdFor(e.videoPath, language),
          VideoSubtitleJobFiles.proofreadDir,
        ),
      ).existsSync(),
    );
    if (!anyProofread) {
      throw const AppVideoSubtitleStartRefused(
        AppVideoSubtitleStartProblem.nothingToRerun,
      );
    }
    return _launch(
      target,
      AppVideoSubtitleOptions(proofread: true, language: language),
      consistencyOnly: true,
    );
  }

  AppVideoSubtitleJob _launch(
    AppVideoSubtitleTarget target,
    AppVideoSubtitleOptions options, {
    required bool consistencyOnly,
  }) {
    final AppVideoSubtitleJob? active = _active;
    if (active != null && active.isRunning) {
      throw AppVideoSubtitleStartRefused(
        AppVideoSubtitleStartProblem.busy,
        activeJob: active,
      );
    }
    // 校对任务的 S0 会读整表、生成、整表写回：同一张表正在单独重新生成时不起
    // （HBK-AUDIT-039；反方向见 [glossaryWriterFor]）。
    if (options.proofread &&
        options.useGlossary &&
        isGlossaryRegenerating(target.work, language: options.language)) {
      throw const AppVideoSubtitleStartRefused(
        AppVideoSubtitleStartProblem.glossaryRegenerating,
      );
    }
    if (target.episodes.isEmpty) {
      throw const AppVideoSubtitleStartRefused(
        AppVideoSubtitleStartProblem.noLocalEpisodes,
      );
    }
    final AiProviderConfig? provider = options.proofread
        ? _settings.proofreadProvider
        : null;
    final AiProviderConfig? cloud = options.cloudTranscription
        ? _settings.cloudTranscriptionProvider
        : null;
    if ((options.cloudTranscription && cloud == null) ||
        (options.proofread && provider == null)) {
      throw const AppVideoSubtitleStartRefused(
        AppVideoSubtitleStartProblem.noProvider,
      );
    }
    final AppVideoSubtitleJob job = AppVideoSubtitleJob._(
      target: target,
      options: options,
      consistencyOnly: consistencyOnly,
    );
    final AppSubtitleOutputSink sink = _sinkOf(target);
    job.mirror =
        _jobRegistry.start(
            kind: sink.mirrorKind,
            bookUid: sink.mirrorSubject(target),
          )
          ..onCancel = job.cancel
          ..works = <String>{
            for (final AppVideoSubtitleEpisode e in target.episodes) ?e.bookUid,
            for (final AppVideoSubtitleUnavailable u in target.unavailable)
              ?u.bookUid,
          };
    _active = job;
    _latestByTarget[target.key] = job;
    unawaited(_run(job, provider, cloud));
    return job;
  }

  Future<void> _run(
    AppVideoSubtitleJob job,
    AiProviderConfig? provider,
    AiProviderConfig? cloud,
  ) async {
    ({AiTextCompleter completer, void Function() close})? ai;
    WebKnowledgeClient? web;
    WebSearchClient? search;
    try {
      // 等已经在写的字幕稿写回落定（[exclusiveTranscript]）。
      await exclusiveTranscript(() async {});
      final Directory root = await _jobsRoot();
      final AppVideoSubtitleTarget target = job.target;
      List<String> videoPaths = target.videoPaths;
      final VideoSubtitleLanguage language = job.options.language;
      VideoSubtitleSegmenterMode mode = job.options.segmenter;
      AsrAudioProfile? audioProfile = job.options.audioProfile;
      bool wantFrames = job.options.frames;
      String? cloudId = cloud == null
          ? null
          : cloudVideoSubtitleRecognizerId(cloud);
      if (job.consistencyOnly) {
        final List<String> rerun = <String>[];
        String? recognizerId;
        // 只重跑写法统一：带不带画面由管线逐集沿用上次校对时的开关；这里只看有没有哪一集
        // 用得着画面来源（缺了的校对批要按原来的条件补）。
        wantFrames = false;
        for (final String video in videoPaths) {
          final Directory dir = Directory(
            p.join(root.path, videoSubtitleJobIdFor(video, language)),
          );
          final bool proofread = Directory(
            p.join(dir.path, VideoSubtitleJobFiles.proofreadDir),
          ).existsSync();
          if (!proofread) continue;
          await resetVideoSubtitleJobFrom(dir, VideoSubtitleStage.consistency);
          rerun.add(video);
          recognizerId ??= _recordedRecognizer(dir);
          if (_recordedFrames(dir)) wantFrames = true;
        }
        if (rerun.isEmpty) {
          job.errorMessage = t.video_subtitle_ai_nothing_to_rerun;
          job._finish(AppVideoSubtitleJobStatus.failed);
          return;
        }
        videoPaths = rerun;
        // 沿用跑校对时的识别器（分段方式与素材）：换识别器会找不到
        // `drafts.<id>.json`、整集重新识别。
        mode = recognizerId == null || _isSlidingRecognizer(recognizerId)
            ? VideoSubtitleSegmenterMode.window
            : VideoSubtitleSegmenterMode.moss;
        audioProfile = _recognizerAudioProfile(recognizerId);
        if (recognizerId != null &&
            _CloudSubtitleRecognizer.recordedId.hasMatch(recognizerId)) {
          cloudId = recognizerId;
        }
      }
      final VideoSubtitleRecognizerChoice choice;
      if (cloudId != null) {
        choice = VideoSubtitleRecognizerChoice(
          recognizer: _CloudSubtitleRecognizer(
            id: cloudId,
            language: language,
            provider: cloud,
          ),
        );
      } else {
        audioProfile ??= await asrAudioProfileFor(target, language);
        throwIfSubtitleCancelled(job._cancel);
        choice = await _resolveRecognizer(
          mode: mode,
          mossBackend: job.options.mossBackend,
          language: language,
          audioProfile: audioProfile,
        );
      }
      throwIfSubtitleCancelled(job._cancel);
      final String? mossReason = choice.mossUnavailableReason;
      job
        ..recognizerId = choice.recognizer.id
        ..mossProblem = mossReason == null
            ? null
            : VideoSubtitleMossProblem(
                code: choice.mossUnavailableCode,
                reason: mossReason,
              );
      VideoSubtitleAiConfig? aiConfig;
      if (provider != null) {
        ai = _completerFactory(provider, cancelled: job._cancel.whenCancelled);
        final List<WebKnowledgeSite> sites = _settings.webKnowledgeSites;
        web = sites.isEmpty ? null : _webKnowledge(sites);
        final WebSearchConfig? searchConfig = _settings.webSearch;
        search = searchConfig != null && searchConfig.isUsable
            ? WebSearchClient(config: searchConfig)
            : null;
        aiConfig = VideoSubtitleAiConfig(
          completer: ai.completer,
          glossaryStore: glossaryStore,
          webKnowledge: web,
          proofreadConcurrency: provider.batchConcurrency,
          regenerateGlossary: job.options.regenerateGlossary,
          // 画面只发给开了图片输入的提供商：收不了图的端点会整批报错。
          frames: wantFrames && provider.acceptsImages
              ? target.frameSource ?? _frameSource
              : null,
          otherSubtitles: job.options.otherSubtitles,
          useGlossary: job.options.useGlossary,
        );
      }
      final SubtitleEvidenceSource? collected = _evidenceSource == null
          ? _defaultEvidenceSource(target)
          : _evidenceSource(target);
      final AppSubtitleOutputSink sink = _sinkOf(target);
      final VideoSubtitlePipeline pipeline = VideoSubtitlePipeline(
        recognizer: choice.recognizer,
        jobsRoot: root,
        exportDirFor: sink.exportDirFor,
        // 样式参考只对视频有意义（音乐的产物只取 SRT 入歌词库）。
        styleReference: sink.usesStyleReference
            ? loadSubtitleStyleReference
            : null,
        language: language,
        ai: aiConfig,
        probeDurationMs: _probeDurationMs,
        // 播放器当前音轨（[AppVideoSubtitleEpisode.audioTrack]）→ 识别的流序号。
        resolveAudioStream: (String videoPath, int audioTrack) async =>
            videoSubtitleAudioStreamForTrack(
              await _probeAudioTracks(videoPath),
              audioTrack,
              language,
            ),
        // 播放器里对照着的其它语言字幕（工作台交过来的）并进自动收集的证据。
        evidence: collected == null || job.options.pinnedEvidence.isEmpty
            ? collected
            : SubtitleEvidenceWithPinnedTracks(
                inner: collected,
                pinned: job.options.pinnedEvidence,
              ),
        // 歌词补齐要 AI 认歌 / 对齐：没开 AI 不装。
        lyricsFinder: aiConfig == null
            ? null
            : _lyricsFinder(webSearch: search),
      );
      final VideoSubtitlePipelineResult result = await pipeline.run(
        videoPaths: videoPaths,
        work: target.work,
        wholeSeason: target.wholeSeason && !job.consistencyOnly,
        onProgress: job._onProgress,
        cancel: job._cancel,
        // 从播放页发起的集识别播放器当前音轨；只重跑写法统一时沿用上次识别的轨。
        audioTracks: <String, int>{
          for (final AppVideoSubtitleEpisode e in target.episodes)
            if (e.audioTrack case final int track) e.videoPath: track,
        },
        consistencyOnly: job.consistencyOnly,
      );
      job.result = result;
      // 登记逐集独立（BUG-5008）：一集写库抛错不能让后面已经导出的集都不登记。
      // 全部登记完再按第一处错误把任务判失败（原因照旧给人看、进错误日志）。
      Object? registerError;
      for (final VideoSubtitleEpisodeResult r in result.episodes) {
        for (final AppVideoSubtitleEpisodeProgress e in job.episodes) {
          if (e.episode.videoPath == r.videoPath) e.result = r;
        }
        final String? styledError = r.styledError;
        if (styledError != null) {
          // ASS 是可选阶段：失败不影响 SRT，但要进错误日志可查。
          ErrorLogService.instance.log(
            'video.subtitlePipeline.styledAss',
            '${r.videoPath}: $styledError',
          );
        }
        final bool reuse =
            sink.registersSkippedExisting &&
            r.status == VideoSubtitleEpisodeStatus.skippedExistingSubtitle &&
            r.outputPath != null;
        if (!r.exported && !reuse) continue;
        final AppVideoSubtitleEpisode? episode = target.episodes
            .where((AppVideoSubtitleEpisode e) => e.videoPath == r.videoPath)
            .firstOrNull;
        if (episode == null) continue;
        try {
          job.registeredBookUids.addAll(await sink.register(episode, r));
        } catch (error, stack) {
          ErrorLogService.instance.log(
            'video.subtitlePipeline.register',
            '${r.videoPath}: $error',
            stack,
          );
          registerError ??= error;
        }
      }
      if (registerError != null) {
        job.errorMessage = '$registerError';
        job._finish(AppVideoSubtitleJobStatus.failed);
        return;
      }
      job._finish(AppVideoSubtitleJobStatus.succeeded);
    } on SubtitlePipelineCancelled {
      job._finish(AppVideoSubtitleJobStatus.cancelled);
    } on AiChatFailure catch (failure) {
      job.aiFailure = SubtitleAiRequestFailure(failure.message);
      job._finish(AppVideoSubtitleJobStatus.pausedAiFailure);
    } on SubtitleAiRequestFailure catch (failure) {
      job.aiFailure = failure;
      job._finish(AppVideoSubtitleJobStatus.pausedAiFailure);
    } on SubtitleGlossaryValidationFailure catch (failure) {
      job.glossaryFailure = failure;
      job._finish(AppVideoSubtitleJobStatus.glossaryInvalid);
    } on VideoSubtitleRecognizeFailure catch (failure) {
      job.errorMessage = failure.message;
      job._finish(AppVideoSubtitleJobStatus.failed);
    } catch (error, stack) {
      ErrorLogService.instance.log('video.subtitlePipeline', error, stack);
      job.errorMessage = '$error';
      job._finish(AppVideoSubtitleJobStatus.failed);
    } finally {
      ai?.close();
      web?.close();
      search?.close();
      if (identical(_active, job)) _active = null;
    }
  }

  /// 任务目录记的识别器是不是滑窗（混音 / 歌曲两种 id）。
  static bool _isSlidingRecognizer(String id) =>
      id == kSlidingVideoSubtitleRecognizerId ||
      id == kSlidingSongVideoSubtitleRecognizerId;

  /// 任务目录记的识别器是按哪种素材识别的（null = 没记，交给
  /// [asrAudioProfileFor]）。
  static AsrAudioProfile? _recognizerAudioProfile(String? id) => switch (id) {
    null => null,
    kSlidingSongVideoSubtitleRecognizerId ||
    kMossSongVideoSubtitleRecognizerId => AsrAudioProfile.song,
    _ => AsrAudioProfile.mixedAudio,
  };

  /// 任务目录记的「上次校对带没带画面参考」（`state.json` 的 `frames`）。
  static bool _recordedFrames(Directory dir) {
    final File state = File(p.join(dir.path, VideoSubtitleJobFiles.state));
    if (!state.existsSync()) return false;
    try {
      final Object? decoded = jsonDecode(state.readAsStringSync());
      return decoded is Map && decoded['frames'] == true;
    } on FormatException {
      return false;
    }
  }

  static String? _recordedRecognizer(Directory dir) {
    final File state = File(p.join(dir.path, VideoSubtitleJobFiles.state));
    if (!state.existsSync()) return null;
    try {
      final Object? decoded = jsonDecode(state.readAsStringSync());
      final Object? id = decoded is Map ? decoded['recognizer'] : null;
      return id is String && id.isNotEmpty ? id : null;
    } on FormatException {
      return null;
    }
  }
}
