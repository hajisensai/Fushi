/// 视频字幕管线的编排（日语 / 普通话，见 [VideoSubtitleLanguage]）（spec `2026-10-19-video-asr-llm-subtitle-pipeline` 第 3、5 节；
/// 整体顺序移植自基准 `subtitle_series.py`，导出规则移植自 `export_final.py`）。
///
/// 单集与整季同一入口 [VideoSubtitlePipeline.run]（整季 = 多个视频共享一个作品
/// 上下文）：
///
/// ```
/// 识别全部集 → S0 专名表（每作品一次）→ 每集 S3 校对 → S4 写法统一
///   → 短视频 S5 歌曲判定 → S5 长条拆分（注入点）→ 导出 <视频名>.<后缀>.srt
///   （+ 有样式参考时 <视频名>.<后缀>.ass，见 subtitle_ass_style_transfer.dart）
/// ```
///
/// AI 关闭（[VideoSubtitlePipeline.ai] 为 null）时跳过 S0/S3/S4/歌曲判定，只做
/// 识别 + 拆分 + 导出。
///
/// 任务目录 `<jobsRoot>/<videoSubtitleJobIdFor(视频, 语言)>/` 里落各阶段产物：
/// `drafts.<识别器 id>.json`、`proofread/<批>.json`、`consistency.json`、
/// `final.json`、`state.json`；**已落盘的阶段视为完成**，续跑直接复用。AI 请求
/// 失败抛 [SubtitleAiRequestFailure]，缓存保留，重跑即续。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/asr/asr_job_tree.dart';
import 'package:fushi_asr_core/asr_core.dart' show AsrCueTokenTiming;
import 'package:fushi_core/fushi_core.dart' show fushiDebugPrint;
import 'package:fushi_asr_subtitles/asr_subtitles.dart'
    show SubtitleCue, SubtitleFormat, renderSubtitles, subtitleCueCharTimes;
import 'package:fushi_engine/media/video/disc/disc_format.dart'
    show isDiscMemberPath;
import 'package:fushi_engine/media/video/video_member_file.dart';
import 'package:fushi_engine/ai/web_knowledge.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/ai_text_completer.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_ass_style_reference_loader.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_ass_style_transfer.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_clip_classifier.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_consistency_pass.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_display_split.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_draft.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_evidence.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_evidence_fusion.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_evidence_loader.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_frame_reference.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_song_lyrics.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary_builder.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_pipeline_cancel.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_proofreader.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer.dart';
import 'package:fushi_engine/media/video/video_duration_probe.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/foundation/storage_area.dart';

/// 管线阶段（进度回调与断点重置用）。
enum VideoSubtitleStage {
  recognize,
  glossary,
  proofread,
  consistency,
  songCheck,

  /// S4s 歌词补齐（有查歌词后端且开了 AI 才跑）。
  lyrics,
  split,
  export,
}

/// 一次进度回报。[fraction] 是**该阶段内**的 0~1（整季时按集数折算）。
class VideoSubtitleProgress {
  const VideoSubtitleProgress({
    required this.stage,
    required this.fraction,
    required this.message,
    this.videoPath,
    this.episodeIndex,
    this.episodeCount,
  });

  final VideoSubtitleStage stage;
  final double fraction;
  final String message;

  /// 当前在处理的视频（作品级阶段 S0 / 歌曲判定为 null）。
  final String? videoPath;
  final int? episodeIndex;
  final int? episodeCount;

  @override
  String toString() =>
      'VideoSubtitleProgress(${stage.name} '
      '${(fraction * 100).toStringAsFixed(0)}% $message)';
}

/// 长条拆分注入点（S5）。生产默认 [splitSubtitleDraftCuesForDisplay]（全角标点 +
/// 句末拆分，切点取 token 时间）；显式传 null = 不拆（测试用）。只许改时间切分与
/// 文字分配，不许增删正文。
typedef SubtitleDisplaySplitter =
    List<SubtitleDraftCue> Function(List<SubtitleDraftCue> cues);

/// 一集的最终去向。
enum VideoSubtitleEpisodeStatus {
  /// 写了 `<视频名>.<后缀>.srt`。
  exported,

  /// 同名字幕已存在（不是本管线写的），改写了 `<视频名>.<后缀>.asr.srt`。
  exportedAsAsr,

  /// 整季模式：这一集已有 `<视频名>.<后缀>.srt`，没识别。
  skippedExistingSubtitle,

  /// 同名字幕与 `.asr.srt` 都已存在且都不是本管线写的：不覆盖，跳过。
  skippedBothExist,

  /// 短视频被判为纯歌曲（NC OP/ED、MV）。
  skippedSong,

  /// 不足 3 行，或 ≥60% 的行是 `♪` 歌词：当作歌曲 / 片段，不导出。
  skippedNoDialogue,
}

/// 一集的结果。
class VideoSubtitleEpisodeResult {
  const VideoSubtitleEpisodeResult({
    required this.videoPath,
    required this.status,
    this.outputPath,
    this.styledOutputPath,
    this.styleReference,
    this.styledError,
    this.removedOutputPaths = const <String>[],
    this.reason,
    this.cueCount = 0,
    this.evidenceLabels = const <String>[],
    this.gapFilledCount = 0,
    this.lyricsCueCount = 0,
  });

  final String videoPath;
  final VideoSubtitleEpisodeStatus status;

  /// 写出的字幕路径（导出时）。
  final String? outputPath;

  /// 按参考 ASS 套了样式的 `<视频名>.<后缀>.ass`（同 [outputPath] 的目录与
  /// `.asr` 退路规则）；没有参考、目标被别人的文件占着或 ASS 阶段失败时为 null。
  final String? styledOutputPath;

  /// 样式来源（参考 ASS 的文件名或内嵌轨标签）。
  final String? styleReference;

  /// ASS 可选阶段失败的原因（找参考 / 渲染 / 写文件 / 清理过期 ASS 抛的异常）。
  /// 这一阶段失败不影响本集的 SRT 导出（[status] 仍是导出），调用方据此上报。
  final String? styledError;

  /// 本轮删掉的本管线旧产物：上一轮写过、这一轮不再导出的 ASS（参考没了、
  /// 落点从 `.ass` 换到 `.asr.ass` 等）。条目若还登记着其中某个，调用方应改登记
  /// 本轮的产物。
  final List<String> removedOutputPaths;

  /// 跳过的原因（英文短句，排查用；UI 按 [status] 出文案）。
  final String? reason;
  final int cueCount;

  /// 这一集用上的证据轨（已有字幕 / OCR）的标签。
  final List<String> evidenceLabels;

  /// 缺口补齐从证据插回的行数。
  final int gapFilledCount;

  /// 换成了查到的正确歌词的行数。
  final int lyricsCueCount;

  bool get exported =>
      status == VideoSubtitleEpisodeStatus.exported ||
      status == VideoSubtitleEpisodeStatus.exportedAsAsr;
}

/// 一次管线运行的结果。
class VideoSubtitlePipelineResult {
  const VideoSubtitlePipelineResult({
    required this.episodes,
    required this.usage,
    this.glossary,
    this.glossaryRegenerated = false,
    this.glossaryIdentityUnverified = false,
    this.glossaryHeardNames = const <String>[],
    this.glossaryMissingNames = const <String>[],
  });

  final List<VideoSubtitleEpisodeResult> episodes;

  /// 累计 AI 用量：本次调用的 + 各阶段缓存里记着的当时用量（续跑后也是整任务的
  /// 总账）。专名表只计本次真生成的那一次（存储契约不存用量）。
  final SubtitleAiUsageTally usage;

  /// 本次用的专名表（AI 关闭 / 专名表关着 / 无需校对时为 null）。
  final SubtitleGlossary? glossary;
  final bool glossaryRegenerated;

  /// 专名表的身份校验没过但作品身份来自刮削（只警告不拦，见
  /// `SubtitleGlossaryBuildResult.identityUnverified`）；附听到 / 没听到的人名。
  final bool glossaryIdentityUnverified;
  final List<String> glossaryHeardNames;
  final List<String> glossaryMissingNames;
}

/// AI 校对的装配：null = AI 关闭。
class VideoSubtitleAiConfig {
  const VideoSubtitleAiConfig({
    required this.completer,
    required this.glossaryStore,
    this.webKnowledge,
    this.proofreadConcurrency = 4,
    this.regenerateGlossary = false,
    this.settings,
    this.frames,
    this.otherSubtitles = true,
    this.useGlossary = true,
  });

  final AiTextCompleter completer;
  final SubtitleGlossaryStore glossaryStore;
  final SettingMap? settings;
  final WebKnowledgeClient? webKnowledge;

  /// 画面参考的取帧来源：非 null = S3 每批附上对应时刻的画面
  /// （`subtitle_frame_reference.dart`）。**装配方只在提供商能收图
  /// （`AiProviderConfig.acceptsImages`）且用户开了画面参考时才给**；null = 纯文字校对。
  final SubtitleFrameSource? frames;

  /// 视频已有的其它语言字幕（旁边的文件、内嵌轨、播放器里对照着的）交不交给 AI 对照。
  /// 关着只留与识别语言相同的证据（补漏行用）。
  final bool otherSubtitles;

  /// 用不用本作专名表：关着不生成、不读，校对与写法统一都按空表跑。
  final bool useGlossary;

  /// S3 同时在途的批数（提供商 rpm 由 `AiChatClient` 限频器把关）。
  final int proofreadConcurrency;

  /// 资料没变也重新生成专名表（用户点「重新生成」）。
  final bool regenerateGlossary;
}

/// 视频字幕管线在 `asr_jobs` 下的任务树：任务根 `video_subtitles`，原盘成员的字幕产物
/// 落在它下面的 `disc_out`（库行的字幕选择指着，随库行删除回收，见
/// `deleteVideoSubtitleDiscOutputs`）。布局只在这里写一次，存储页也从它枚举条目。
const AsrJobTree kVideoSubtitleJobTree = AsrJobTree(
  name: 'video_subtitles',
  registeredOutputDirName: 'disc_out',
);

/// 管线任务目录的根：`<数据根>/asr_jobs/video_subtitles`。app 前台、app 当 host、
/// 无头服务端（任务与 `subgen` 命令）都用这一处，同一视频在哪条入口跑都续同一份
/// 缓存。与上游转录任务目录（`<数据根>/asr_jobs/<sha1>`）同级不冲突。
Directory videoSubtitleJobsRootUnder(Directory supportRoot) => Directory(
  kVideoSubtitleJobTree.rootUnder(
    EngineStorageArea.asrJobs.pathUnder(supportRoot.path),
  ),
);

/// 原盘成员（蓝光整卷 / 分集 `.mpls`、DVD title）的默认字幕导出目录：
/// `<任务根>/disc_out/<videoSubtitleJobId(成员路径)>`。不是原盘成员返回 null。
///
/// 原盘的「媒体旁」是盘结构内部（`BDMV/PLAYLIST`）：挂载的 ISO、光驱、只读共享根本
/// 写不进去，写得进也是往盘结构里塞文件；那里也不是播放页找字幕的地方（原盘会话的
/// 外挂字幕靠库里登记的 `subtitleSource` 列出）。所以产物一律落在 app 自有目录，按成员
/// 身份分目录（各盘同名 `00001.mpls` 很常见，同一目录会互相判成「已有同名字幕」）。
/// app 本机、app / 服务端当 host、服务端 `subgen` 都经 [VideoSubtitlePipeline] 的默认
/// 落点走这一处。
Directory? videoSubtitleDiscExportDir(Directory jobsRoot, String mediaPath) =>
    isDiscMemberPath(mediaPath)
    ? Directory(
        p.join(
          jobsRoot.path,
          kVideoSubtitleJobTree.registeredOutputDirName!,
          videoSubtitleJobId(mediaPath),
        ),
      )
    : null;

/// 没有指定导出目录时 [mediaPath] 的字幕落在哪：原盘成员 →
/// [videoSubtitleDiscExportDir]，其余 → 媒体旁。
String videoSubtitleDefaultExportDir(Directory jobsRoot, String mediaPath) =>
    videoSubtitleDiscExportDir(jobsRoot, mediaPath)?.path ??
    p.dirname(mediaPath);

/// 日语任务目录名：`sha1(视频文件名 + '|' + 身份)`。其它语言用
/// [videoSubtitleJobIdFor]。
///
/// 身份：路径本身装着全部媒体字节的单文件取字节数；原盘成员（蓝光整卷 / 分集 `.mpls`、
/// DVD title）路径本身不是媒体文件（分集与 DVD title 是虚拟路径、整卷 `.mpls` 只是
/// 几百字节的索引，各盘同名同长常见），取 `disc:<规整后的完整路径>`；其余（网络流、
/// `.strm`、文件不在）按 0。
String videoSubtitleJobId(String videoPath) {
  final String identity;
  if (hasLocalSingleMediaFileSync(videoPath)) {
    identity = '${File(videoPath).lengthSync()}';
  } else if (isDiscMemberPath(videoPath)) {
    identity = 'disc:${p.normalize(videoPath)}';
  } else {
    identity = '0';
  }
  return sha1
      .convert(utf8.encode('${p.basename(videoPath)}|$identity'))
      .toString();
}

/// [path] 是不是本管线按**默认布局**（后缀 `ja`、导出到媒体旁，即 app 视频库的口径）
/// 给 [mediaPath] 写的字幕：与管线自己的「是不是我的产物」同一判据——任务目录
/// `state.json` 记的内容哈希对得上，或是只有本管线会写的 `.ja.asr.srt` / `.ja.asr.ass`
/// 退路名。给存量迁移按路径认产物用（纯音频旧视频行搬去音乐库时，带走生成过的字幕）。
bool isDefaultVideoSubtitlePipelineOutput({
  required Directory jobsRoot,
  required String mediaPath,
  required String path,
}) {
  final String asrSrt = p.join(
    p.dirname(mediaPath),
    '${p.basenameWithoutExtension(mediaPath)}.ja.asr.srt',
  );
  if (p.equals(path, asrSrt) ||
      p.equals(path, p.setExtension(asrSrt, '.ass'))) {
    return true;
  }
  return _JobState.load(
    Directory(p.join(jobsRoot.path, videoSubtitleJobId(mediaPath))),
  ).wrote(path);
}

/// [language] 的任务目录名：日语就是 [videoSubtitleJobId]（已有缓存照用），其它语言
/// 加 `.<语言>`（[VideoSubtitleLanguage.jobId]）。
String videoSubtitleJobIdFor(
  String videoPath,
  VideoSubtitleLanguage language,
) => language.jobId(videoSubtitleJobId(videoPath));

/// 从播放器当前音轨换算识别音轨（[resolveVideoSubtitleAudioStream]）：[audioTrack] 是
/// 0 起的音轨序号，返回全局流序号；与按语言挑的同一条时返回 null。
typedef VideoSubtitleAudioStreamResolver =
    Future<int?> Function(String videoPath, int audioTrack);

/// 识别阶段（S1/S2）的工作目录：按语言挑的音轨（[audioStream] 为 null）就是任务目录
/// [jobDir] 本身（改版前的缓存照用）；指定了音轨的放进 `<任务目录>/<任务目录名>.s<序号>`。
///
/// 子目录名带任务目录名：抽出的音轨文件名取工作目录名（[videoSubtitleAudioFileName]），
/// 上游转录缓存按「音频文件名 + 字节数」认任务——各视频同名会互相拿错转录稿。
Directory videoSubtitleRecognizeDir(Directory jobDir, int? audioStream) =>
    audioStream == null
    ? jobDir
    : Directory(
        p.join(jobDir.path, '${p.basename(jobDir.path)}.s$audioStream'),
      );

/// 各阶段产物的文件名。
abstract final class VideoSubtitleJobFiles {
  static String drafts(String recognizerId) => 'drafts.$recognizerId.json';
  static const String proofreadDir = 'proofread';
  static const String consistency = 'consistency.json';
  static const String finalCues = 'final.json';
  static const String state = 'state.json';

  /// 证据轨缓存（按来源身份 + 识别器作废）。
  static const String evidence = 'evidence.json';

  /// 上一次 AI 校对实际用的那份证据。与 [evidence] 分开存：后者每次运行按来源重收，关 AI
  /// 跑一遍也会换掉它，「只重跑写法统一」要认的却是付过费的校对当时那份。
  static const String proofreadEvidence = 'evidence.proofread.json';

  /// 歌词补齐的逐段结果。
  static const String lyrics = 'lyrics.json';

  /// 整个 [VideoSubtitlePipeline.jobsRoot] 共用的歌曲判定缓存（按任务 id）。
  static const String clipKinds = 'clip_kinds.json';
}

/// 让某一集从 [stage] 起重跑：删掉该阶段及之后的产物（例如用户改了专名表后只重跑
/// S4：`resetVideoSubtitleJobFrom(dir, VideoSubtitleStage.consistency)`）。
Future<void> resetVideoSubtitleJobFrom(
  Directory jobDir,
  VideoSubtitleStage stage, {
  String? recognizerId,
}) async {
  Future<void> rm(String name) async {
    final FileSystemEntity e =
        FileSystemEntity.isDirectorySync(p.join(jobDir.path, name))
        ? Directory(p.join(jobDir.path, name))
        : File(p.join(jobDir.path, name));
    if (e.existsSync()) await e.delete(recursive: true);
  }

  final int from = stage.index;
  if (from <= VideoSubtitleStage.recognize.index && recognizerId != null) {
    await rm(VideoSubtitleJobFiles.drafts(recognizerId));
  }
  if (from <= VideoSubtitleStage.proofread.index) {
    await rm(VideoSubtitleJobFiles.proofreadDir);
  }
  if (from <= VideoSubtitleStage.consistency.index) {
    await rm(VideoSubtitleJobFiles.consistency);
  }
  if (from <= VideoSubtitleStage.lyrics.index) {
    await rm(VideoSubtitleJobFiles.lyrics);
  }
  if (from <= VideoSubtitleStage.split.index) {
    await rm(VideoSubtitleJobFiles.finalCues);
  }
}

/// 管线写字幕时在 `state.json` 里记下的作者标记。
const String kVideoSubtitlePipelineWriter = 'fushi-video-subtitle-pipeline';

/// 证据收集规则的版本，进 `evidence.json` 的缓存键：收集规则改了（例如 v2 起时间轴没
/// 对上的外挂轨不再收），旧缓存要作废重收。
const int kSubtitleEvidenceCollectVersion = 2;

/// 视频字幕管线。
class VideoSubtitlePipeline {
  VideoSubtitlePipeline({
    required this.recognizer,
    required this.jobsRoot,
    this.ai,
    this.displaySplitter = splitSubtitleDraftCuesForDisplay,
    this.language = VideoSubtitleLanguage.japanese,
    String? subtitleSuffix,
    this.exportDir,
    this.exportDirFor,
    this.styleReference = loadSubtitleStyleReference,
    this.evidence = const SubtitleEvidenceCollector(),
    this.lyricsFinder,
    Future<int?> Function(String videoPath)? probeDurationMs,
    VideoSubtitleAudioStreamResolver? resolveAudioStream,
    DateTime Function()? clock,
  }) : subtitleSuffix = subtitleSuffix ?? language.tag,
       _probeDurationMs = probeDurationMs ?? probeVideoDurationMs,
       _resolveAudioStream =
           resolveAudioStream ?? _defaultAudioStreamResolver(language),
       _clock = clock ?? DateTime.now;

  static VideoSubtitleAudioStreamResolver _defaultAudioStreamResolver(
    VideoSubtitleLanguage language,
  ) =>
      (String videoPath, int audioTrack) => resolveVideoSubtitleAudioStream(
        videoPath: videoPath,
        audioTrack: audioTrack,
        language: language,
      );

  /// [recognizer] 必须是按同一语言建的（`resolveVideoSubtitleRecognizer(language:)`）。
  final VideoSubtitleRecognizer recognizer;

  /// 字幕语言：任务目录与专名表键怎么隔开、各 AI 阶段用哪套提示词、证据的目标语言。
  final VideoSubtitleLanguage language;

  /// 任务目录的根（调用方给，如 `<数据根>/asr_jobs/video_subtitles`）。
  final Directory jobsRoot;
  final VideoSubtitleAiConfig? ai;
  final SubtitleDisplaySplitter? displaySplitter;

  /// 输出文件后缀：`<视频名>.<后缀>.srt`；默认 [VideoSubtitleLanguage.tag]。
  final String subtitleSuffix;

  /// 字幕写到哪个目录；null = 默认落点（[videoSubtitleDefaultExportDir]：视频旁，播放页
  /// 的 sidecar 探测直接加载；原盘成员落到任务根下的 `disc_out`）。给了就全部写进这个
  /// 目录（CLI `--out-dir`：不碰视频目录），已有字幕的判定也看这个目录。
  final Directory? exportDir;

  /// 按媒体路径给导出目录（优先于 [exportDir]；返回 null = 回落 [exportDir] / 默认落点）。
  /// 音乐库用它把每个音频的字幕放进应用自有的独立目录：曲库里大量同名 `01.flac`
  /// 写进同一个 [exportDir] 会互相判成「已有同名字幕（非本管线）」。
  final Directory? Function(String mediaPath)? exportDirFor;

  String _exportDirOf(String mediaPath) =>
      exportDirFor?.call(mediaPath)?.path ??
      exportDir?.path ??
      videoSubtitleDefaultExportDir(jobsRoot, mediaPath);

  /// 样式参考（同一视频已有的 ASS，通常是别的语言）：找得到参考时，SRT 之外再按
  /// 参考的样式 / 位置导出一份 `<视频名>.<后缀>.ass`。生产默认
  /// [loadSubtitleStyleReference]，app 本机、host 任务、服务端 `subgen` 都走这一处；
  /// 显式传 null = 只出 SRT（测试用）。
  final SubtitleStyleReferenceLoader? styleReference;

  /// 证据（同一视频已有的字幕 / 图形字幕 OCR）：同语言的补识别漏掉的行、给校对当
  /// 优先写法，他言語给校对当判断依据（spec `2026-11-04-video-subtitle-multisource-
  /// evidence`）。生产默认 [SubtitleEvidenceCollector]（不带 OCR；app 注入带 OCR 的）；
  /// 显式传 null = 不用证据（测试用）。
  final SubtitleEvidenceSource? evidence;

  /// 查歌词的后端：给了且开了 AI 才做歌词补齐（S4s）；null = 不补歌词。
  final SubtitleLyricsFinder? lyricsFinder;
  final Future<int?> Function(String videoPath) _probeDurationMs;
  final VideoSubtitleAudioStreamResolver _resolveAudioStream;
  final DateTime Function() _clock;

  /// 目标字幕路径 `<目录>/<视频名>.<后缀>.srt`（目录见 [exportDirFor] / [exportDir]）。
  String subtitlePathFor(String videoPath) => p.join(
    _exportDirOf(videoPath),
    '${p.basenameWithoutExtension(videoPath)}.$subtitleSuffix.srt',
  );

  /// 同名字幕已存在时的退路 `<视频名>.<后缀>.asr.srt`。
  String asrSubtitlePathFor(String videoPath) => p.join(
    _exportDirOf(videoPath),
    '${p.basenameWithoutExtension(videoPath)}.$subtitleSuffix.asr.srt',
  );

  /// 套了参考样式的 ASS：`<视频名>.<后缀>.ass`。
  String styledSubtitlePathFor(String videoPath) =>
      p.setExtension(subtitlePathFor(videoPath), '.ass');

  /// 同名 ASS 已被别人的文件占着时的退路 `<视频名>.<后缀>.asr.ass`。
  String asrStyledSubtitlePathFor(String videoPath) =>
      p.setExtension(asrSubtitlePathFor(videoPath), '.ass');

  Directory jobDirFor(String videoPath) => Directory(
    p.join(jobsRoot.path, videoSubtitleJobIdFor(videoPath, language)),
  );

  /// [audioTrack]（播放器当前音轨；null = 没有播放上下文）→ 识别音轨（null = 按语言挑）。
  Future<int?> _audioStreamFor(String videoPath, int? audioTrack) async =>
      audioTrack == null ? null : _resolveAudioStream(videoPath, audioTrack);

  /// [path] 是不是本管线的产物（不能当证据 / 样式参考读回来，否则上次的识别错误会被
  /// 当成人工字幕自我强化）：
  /// * 内容仍是本管线上次写进去的那份（[_JobState.wrote]，哈希对得上）——路径曾是导出、
  ///   但已被用户改过 / 换成别的字幕的，是别人的文件，照常用；
  /// * `.asr` 退路名（[asrSubtitlePathFor] / [asrStyledSubtitlePathFor]）只有本管线会写，
  ///   任务目录被清掉、换了 jobsRoot 也一律认作产物。
  bool _isOwnOutput(String videoPath, _JobState state, String path) =>
      state.wrote(path) ||
      p.equals(path, asrSubtitlePathFor(videoPath)) ||
      p.equals(path, asrStyledSubtitlePathFor(videoPath));

  /// 跑 [videoPaths]（单集传一个；整季传全部并置 [wholeSeason]）。
  ///
  /// 整季模式下已有 `<视频名>.<后缀>.srt` 的集直接跳过（不识别）。取消抛
  /// [SubtitlePipelineCancelled]；AI 请求失败抛 [SubtitleAiRequestFailure]；专名表
  /// 校验两次重做仍不过抛 [SubtitleGlossaryValidationFailure]。三者都保留已落盘
  /// 的产物，重跑即续。
  ///
  /// 失败时抛出的 [SubtitleAiRequestFailure] / [SubtitleGlossaryValidationFailure] 带着
  /// 这次运行已经花掉的 AI 用量（`usage`）：各阶段自己的账在异常里丢了，这里经
  /// [SubtitleAiSpendingCompleter] 另记一份，失败也如实上报，不显示成 0 次调用。
  ///
  /// [audioTracks]：从播放页发起时各集的「播放器当前音轨」（视频路径 → 0 起的音轨
  /// 序号，ffmpeg `0:a:N`），管线识别那条轨（[resolveVideoSubtitleAudioStream]）；没给的
  /// 集按识别语言挑。[consistencyOnly]：只重跑写法统一——逐集沿用任务目录上次识别用的
  /// 音轨、上次校对的证据与用没用其它语言字幕 / 专名表（换了哪一样都会把识别或校对作废
  /// 重来）。
  Future<VideoSubtitlePipelineResult> run({
    required List<String> videoPaths,
    required SubtitleWorkContext work,
    bool wholeSeason = false,
    void Function(VideoSubtitleProgress progress)? onProgress,
    SubtitleCancelToken cancel = const SubtitleNeverCancel(),
    Map<String, int> audioTracks = const <String, int>{},
    bool consistencyOnly = false,
  }) async {
    final VideoSubtitleAiConfig? config = ai;
    final SubtitleAiSpendingCompleter? spending = config == null
        ? null
        : SubtitleAiSpendingCompleter(config.completer);
    try {
      return await _run(
        videoPaths: videoPaths,
        work: work,
        wholeSeason: wholeSeason,
        onProgress: onProgress,
        cancel: cancel,
        completer: spending,
        audioTracks: audioTracks,
        consistencyOnly: consistencyOnly,
      );
    } on SubtitleAiRequestFailure catch (e, stack) {
      if (spending == null) rethrow;
      Error.throwWithStackTrace(e.withUsage(spending.spent), stack);
    } on SubtitleGlossaryValidationFailure catch (e, stack) {
      if (spending == null) rethrow;
      Error.throwWithStackTrace(e.withUsage(spending.spent), stack);
    }
  }

  Future<VideoSubtitlePipelineResult> _run({
    required List<String> videoPaths,
    required SubtitleWorkContext work,
    required bool wholeSeason,
    required void Function(VideoSubtitleProgress progress)? onProgress,
    required SubtitleCancelToken cancel,
    required AiTextCompleter? completer,
    required Map<String, int> audioTracks,
    required bool consistencyOnly,
  }) async {
    void report(
      VideoSubtitleStage stage,
      double fraction,
      String message, {
      String? videoPath,
      int? index,
    }) => onProgress?.call(
      VideoSubtitleProgress(
        stage: stage,
        fraction: fraction.clamp(0, 1).toDouble(),
        message: message,
        videoPath: videoPath,
        episodeIndex: index,
        episodeCount: index == null ? null : videoPaths.length,
      ),
    );

    final SubtitleAiUsageTally usage = SubtitleAiUsageTally();
    final List<VideoSubtitleEpisodeResult?> results =
        List<VideoSubtitleEpisodeResult?>.filled(videoPaths.length, null);
    final List<_Episode> episodes = <_Episode>[];

    // 一次任务只读一次，避免同一季并行批次用到不同版本的表。
    final SettingMap settings = ai == null
        ? SettingMap.empty
        : ai!.settings ?? await SettingMap.load();
    final String settingKey = settings.fingerprint;

    // 1. 识别全部集（整季模式先剔除已有字幕的集）。
    for (int i = 0; i < videoPaths.length; i++) {
      throwIfSubtitleCancelled(cancel);
      final String video = videoPaths[i];
      if (wholeSeason && File(subtitlePathFor(video)).existsSync()) {
        results[i] = VideoSubtitleEpisodeResult(
          videoPath: video,
          status: VideoSubtitleEpisodeStatus.skippedExistingSubtitle,
          outputPath: subtitlePathFor(video),
          reason: 'subtitle already exists',
        );
        continue;
      }
      final Directory dir = jobDirFor(video);
      await dir.create(recursive: true);
      final _JobState state = _JobState.load(dir);
      // 校对 / 写法统一 / final 都是从某个识别器的稿派生的，缓存文件名里却没有识别
      // 器：换了识别器（滑窗 → MOSS）而不作废它们，批缓存会按批起点把旧稿的修正
      // 套到新稿的同号行上。识别稿本身按识别器分文件，留着。
      final String? previousRecognizer = state.recognizerId;
      if (previousRecognizer != null && previousRecognizer != recognizer.id) {
        await resetVideoSubtitleJobFrom(dir, VideoSubtitleStage.proofread);
      }
      // 识别哪条音轨：从播放页发起的按播放器当前音轨，其余按识别语言挑（null）。换了
      // 轨，下游（校对起）都是从另一份稿派生的，同换识别器一样作废；识别稿与抽出的
      // 音轨按轨分目录（[videoSubtitleRecognizeDir]），换回来还能续用。
      final int? audioStream = consistencyOnly
          ? state.audioStream
          : await _audioStreamFor(video, audioTracks[video]);
      if (state.recognizerId != null && state.audioStream != audioStream) {
        await resetVideoSubtitleJobFrom(dir, VideoSubtitleStage.proofread);
      }
      final Directory recognizeDir = videoSubtitleRecognizeDir(
        dir,
        audioStream,
      );
      final File draftsFile = File(
        p.join(recognizeDir.path, VideoSubtitleJobFiles.drafts(recognizer.id)),
      );
      List<SubtitleDraftCue>? drafts = _readCues(draftsFile);
      if (drafts == null) {
        await recognizeDir.create(recursive: true);
        drafts = await recognizer.recognize(
          videoPath: video,
          workDir: recognizeDir,
          audioStreamIndex: audioStream,
          cancel: cancel,
          onProgress: (double f, String message) => report(
            VideoSubtitleStage.recognize,
            (i + f) / videoPaths.length,
            message,
            videoPath: video,
            index: i,
          ),
        );
        await writeSubtitleJobFileAtomic(
          draftsFile,
          encodeSubtitleDraftCues(drafts),
        );
      }
      final int durationMs =
          state.durationMs ??
          await _probeDurationMs(video) ??
          (drafts.isEmpty ? 0 : drafts.last.endMs);
      state
        ..videoPath = video
        ..recognizerId = recognizer.id
        ..audioStream = audioStream
        ..durationMs = durationMs;
      await state.save(dir);

      // 证据：收集（有缓存用缓存）→ 内容变了就从 S3 起作废（插行会让批起点错位）
      // → 同语言证据补回识别漏掉的行。
      report(
        VideoSubtitleStage.recognize,
        (i + 0.95) / videoPaths.length,
        'collecting existing subtitles',
        videoPath: video,
        index: i,
      );
      final List<SubtitleEvidenceTrack> found = await _loadEvidence(
        video: video,
        dir: dir,
        drafts: drafts,
        state: state,
        reuseCollected: consistencyOnly,
        cancel: cancel,
        onBurnedInProgress: (int done, int total) => report(
          VideoSubtitleStage.recognize,
          (i + 0.95 + 0.05 * done / total) / videoPaths.length,
          'reading on-screen subtitles $done/$total',
          videoPath: video,
          index: i,
        ),
      );
      final VideoSubtitleAiConfig? aiConfig = ai;
      // 收集结果照样整份缓存，用不用其它语言的在这里筛：开关来回切不用重收。只重跑写法
      // 统一时逐集沿用上次校对的选择：证据集合变了会把这一集的校对整个作废重来。
      final bool otherSubtitles = aiConfig == null
          ? true
          : consistencyOnly
          ? state.otherSubtitles ?? true
          : aiConfig.otherSubtitles;
      final List<SubtitleEvidenceTrack> tracks = otherSubtitles
          ? found
          : <SubtitleEvidenceTrack>[
              for (final SubtitleEvidenceTrack t in found)
                if (sameSubtitleLanguage(t.language, _targetLanguage)) t,
            ];
      final String fingerprint = subtitleEvidenceFingerprint(tracks);
      // S3 的批缓存是照着哪份证据、看没看画面、用没用专名表、哪份占位表得来的，全记在
      // state 里；任一样变了就从 S3 起作废。只在开着 AI 时比、也只在开着 AI 时记：关 AI
      // 跑一遍既不看这些开关，也不碰花钱换来的批缓存（不校对的成品自己记着证据指纹，见
      // [_readFinal]）。
      // 画面参考同样逐集沿用：一季里各集开没开过画面可以不同。
      final bool frames =
          aiConfig != null &&
          (consistencyOnly ? state.frames ?? false : aiConfig.frames != null);
      if (aiConfig != null) {
        // 只重跑写法统一时改过的表只用在写法统一上，校对结果不动，记录也不改，下次完整
        // 跑再按开关判。
        final bool useGlossary = consistencyOnly
            ? state.useGlossary ?? true
            : aiConfig.useGlossary;
        if ((state.evidenceFingerprint ?? '') != fingerprint ||
            (state.frames ?? false) != frames ||
            (state.useGlossary ?? true) != useGlossary ||
            state.settingKey != settingKey) {
          await resetVideoSubtitleJobFrom(dir, VideoSubtitleStage.proofread);
        }
        state
          ..evidenceFingerprint = fingerprint
          ..frames = frames
          ..otherSubtitles = otherSubtitles
          ..useGlossary = useGlossary
          ..settingKey = settingKey;
        await state.save(dir);
        await _saveProofreadEvidence(dir, found);
      }
      final SubtitleEvidenceIndex index = SubtitleEvidenceIndex(
        tracks,
        targetLanguage: _targetLanguage,
      );
      final List<SubtitleDraftCue> gapFilled = fillSubtitleGapsFromEvidence(
        drafts,
        index,
      );
      // 不开 AI：画面上的同语言字幕（OCR 证据）与识别行只差几个字时换成画面写法；
      // 开着 AI 交给 S3（它同时看得到识别稿、证据与画面）。
      final List<SubtitleDraftCue> filled = ai == null
          ? correctSubtitleDraftsFromOcrEvidence(gapFilled, index)
          : gapFilled;
      report(
        VideoSubtitleStage.recognize,
        (i + 1) / videoPaths.length,
        'recognized',
        videoPath: video,
        index: i,
      );
      episodes.add(
        _Episode(
          index: i,
          video: video,
          dir: dir,
          drafts: filled,
          state: state,
          evidence: tracks,
          evidenceFingerprint: fingerprint,
          frames: frames,
          evidenceIndex: index,
          gapFilledCount: filled.length - drafts.length,
        ),
      );
    }

    final VideoSubtitleAiConfig? aiConfig = ai;
    SubtitleGlossary? glossary;
    final Map<String, SubtitleGlossary> glossaries =
        <String, SubtitleGlossary>{};
    bool glossaryRegenerated = false;
    SubtitleGlossaryBuildResult? glossaryBuild;

    // 已有 final.json 的集不再校对；它们记着的用量照样进总账。
    final List<_Episode> pending = <_Episode>[];
    for (final _Episode e in episodes) {
      final _FinalCues? done = _readFinal(
        e.finalFile,
        recognizerId: recognizer.id,
        proofread: aiConfig != null,
        evidence: e.evidenceFingerprint,
        lyrics: _lyricsEnabled,
        frames: e.frames,
        glossary: aiConfig?.useGlossary ?? true,
      );
      if (done == null) {
        pending.add(e);
      } else {
        e.finalCues = done.cues;
        usage.addTally(done.usage);
      }
    }

    // 占位标记逐句守恒，所以最终要回填的词就是各集底本里命中的词：缺回填词在花钱
    // 请求之前就报出来，不等到全部校对完才失败。
    for (final _Episode e in pending) {
      for (final SubtitleDraftCue c in e.drafts) {
        settings.substitute(c.text);
      }
    }

    // 2. S0 专名表（每作品一次；ASR 文本只作身份确认，先长后短取样）。
    if (aiConfig != null && aiConfig.useGlossary && pending.isNotEmpty) {
      throwIfSubtitleCancelled(cancel);
      report(VideoSubtitleStage.glossary, 0, 'building glossary');
      final List<_Episode> ordered = <_Episode>[
        ...episodes.where((_Episode e) => !e.isShort),
        ...episodes.where((_Episode e) => e.isShort),
      ];
      // 同一张表的集一起走一次 S0；没有单独选表的集都在作品那一组（通常只有一组）。
      final List<String> keys = <String>{
        for (final _Episode e in pending) work.glossaryKeyFor(e.video),
      }.toList();
      for (int k = 0; k < keys.length; k++) {
        final String key = keys[k];
        final String storeKey = language.glossaryKey(key);
        final SubtitleGlossaryBuildResult built;
        try {
          built =
              await SubtitleGlossaryBuilder(
                settings: settings,
                completer: completer!,
                webKnowledge: aiConfig.webKnowledge,
                language: language,
                clock: _clock,
              ).build(
                context: work,
                episodeTexts: <List<String>>[
                  for (final _Episode e in ordered)
                    if (work.glossaryKeyFor(e.video) == key)
                      <String>[
                        for (final SubtitleDraftCue c in e.drafts) c.text,
                      ],
                ],
                existing: await aiConfig.glossaryStore.load(storeKey),
                force: aiConfig.regenerateGlossary,
                reuseExisting: !work.ownsGlossary(key),
                cancel: cancel,
              );
        } on SubtitleGlossaryValidationFailure catch (e, stack) {
          Error.throwWithStackTrace(e.withGlossaryKey(key), stack);
        }
        usage.addTally(built.usage);
        glossaries[key] = built.glossary;
        glossaryRegenerated = glossaryRegenerated || built.regenerated;
        // 结果里报作品那张；整季全都单独选了表时报第一张。身份警告任一张有就报。
        if (glossary == null || key == work.effectiveGlossaryKey) {
          glossary = built.glossary;
        }
        if (glossaryBuild == null || built.identityUnverified) {
          glossaryBuild = built;
        }
        if (built.regenerated) {
          await aiConfig.glossaryStore.save(storeKey, built.glossary);
        }
        // 报 1 = 全部表写完，之后用户可以放心改表（`AppVideoSubtitleJob`）。
        if (k + 1 < keys.length) {
          report(
            VideoSubtitleStage.glossary,
            (k + 1) / keys.length,
            'glossary ${k + 1}/${keys.length}',
          );
        }
      }
      report(VideoSubtitleStage.glossary, 1, 'glossary ready');
    }

    final String workTitle = settings.mask(language.workTitle(work));

    // 3. 每集 S3 → S4（AI 关闭时识别稿原样往下走）。
    for (int k = 0; k < pending.length; k++) {
      throwIfSubtitleCancelled(cancel);
      final _Episode e = pending[k];
      if (aiConfig == null) {
        e.workingCues = e.drafts;
        continue;
      }
      // 关着专名表 = 按空表校对；开着时上面已经给每一集的键都备好了表。
      final SubtitleGlossary episodeGlossary = aiConfig.useGlossary
          ? glossaries[work.glossaryKeyFor(e.video)]!
          : SubtitleGlossary.empty;
      final SubtitleProofreadResult proofread =
          await SubtitleProofreader(
            settings: settings,
            completer: completer!,
            concurrency: aiConfig.proofreadConcurrency,
            language: language,
          ).proofread(
            // S3 到歌词补齐共用占位稿；原稿、时间轴和只读备选不变。
            cues: settings.isEmpty
                ? e.drafts
                : [
                    for (final SubtitleDraftCue c in e.drafts)
                      c.copyWith(text: settings.mask(c.text)),
                  ],
            title: workTitle,
            glossary: episodeGlossary,
            cacheDir: Directory(
              p.join(e.dir.path, VideoSubtitleJobFiles.proofreadDir),
            ),
            evidence: e.evidenceIndex,
            frames: switch (aiConfig.frames) {
              final SubtitleFrameSource source when e.frames =>
                SubtitleProofreadFrames(videoPath: e.video, source: source),
              _ => null,
            },
            cancel: cancel,
            onProgress: (int done, int total) => report(
              VideoSubtitleStage.proofread,
              (k + done / total) / pending.length,
              'proofreading $done/$total',
              videoPath: e.video,
              index: e.index,
            ),
          );
      e.usage.addTally(proofread.usage);
      throwIfSubtitleCancelled(cancel);
      report(
        VideoSubtitleStage.consistency,
        k / pending.length,
        'unifying spellings',
        videoPath: e.video,
        index: e.index,
      );
      final SubtitleConsistencyResult consistent =
          await SubtitleConsistencyPass(
            settings: settings,
            completer: completer,
            language: language,
          ).run(
            cues: proofread.cues,
            title: workTitle,
            glossary: episodeGlossary,
            cacheFile: File(
              p.join(e.dir.path, VideoSubtitleJobFiles.consistency),
            ),
            cancel: cancel,
          );
      e.usage.addTally(consistent.usage);
      e.workingCues = consistent.cues;
    }

    // 4. 短视频整段判 song / dialogue / mixed（一次请求判完；缓存按任务 id）。
    Map<String, SubtitleClipKind> kinds = <String, SubtitleClipKind>{};
    final List<_Episode> shorts = <_Episode>[
      for (final _Episode e in episodes)
        if (e.isShort) e,
    ];
    if (aiConfig != null && shorts.isNotEmpty) {
      throwIfSubtitleCancelled(cancel);
      report(VideoSubtitleStage.songCheck, 0, 'classifying short clips');
      await jobsRoot.create(recursive: true);
      final SubtitleClipClassification classified =
          await SubtitleClipClassifier(
            completer: completer!,
            language: language,
          ).classify(
            clips: <String, List<String>>{
              for (final _Episode e in shorts)
                e.jobId: <String>[
                  for (final SubtitleDraftCue c
                      in e.finalCues ?? e.workingCues ?? e.drafts)
                    settings.mask(c.text),
                ],
            },
            title: workTitle,
            cacheFile: File(
              p.join(jobsRoot.path, VideoSubtitleJobFiles.clipKinds),
            ),
            cancel: cancel,
          );
      kinds = classified.kinds;
      usage.addTally(classified.usage);
      report(VideoSubtitleStage.songCheck, 1, 'classified');
    }

    // 4b. S4s 歌词补齐（正片里的 OP / ED / 插曲；被判为纯歌曲的短片整段当歌）。
    final SubtitleLyricsFinder? finder = lyricsFinder;
    if (aiConfig != null && finder != null) {
      final List<_Episode> todo = <_Episode>[
        for (final _Episode e in episodes)
          if (e.finalCues == null) e,
      ];
      for (int k = 0; k < todo.length; k++) {
        throwIfSubtitleCancelled(cancel);
        final _Episode e = todo[k];
        report(
          VideoSubtitleStage.lyrics,
          k / todo.length,
          'filling lyrics',
          videoPath: e.video,
          index: e.index,
        );
        final SubtitleLyricsPassResult lyrics =
            await SubtitleLyricsPass(
              settings: settings,
              completer: completer!,
              finder: finder,
              language: language,
            ).run(
              cues: e.workingCues ?? e.drafts,
              workTitle: workTitle,
              cacheFile: File(p.join(e.dir.path, VideoSubtitleJobFiles.lyrics)),
              evidence: e.evidence,
              allSung: kinds[e.jobId] == SubtitleClipKind.song,
              cancel: cancel,
            );
        e.usage.addTally(lyrics.usage);
        e.workingCues = lyrics.cues;
      }
      report(VideoSubtitleStage.lyrics, 1, 'lyrics done');
    }

    // 5. 拆分 → final.json → 导出。
    for (int k = 0; k < episodes.length; k++) {
      throwIfSubtitleCancelled(cancel);
      final _Episode e = episodes[k];
      if (e.finalCues == null) {
        report(
          VideoSubtitleStage.split,
          k / episodes.length,
          'splitting',
          videoPath: e.video,
          index: e.index,
        );
        final List<SubtitleDraftCue> pendingText = e.workingCues ?? e.drafts;
        // 先回填再按显示宽度分割，避免占位符跨行或参与宽度计算。
        final List<SubtitleDraftCue> working = settings.isEmpty
            ? pendingText
            : [
                for (final SubtitleDraftCue c in pendingText)
                  c.copyWith(text: settings.restore(c.text)),
              ];
        e.finalCues = displaySplitter?.call(working) ?? working;
        await writeSubtitleJobFileAtomic(
          e.finalFile,
          const JsonEncoder.withIndent(' ').convert(<String, Object?>{
            'cues': <Map<String, Object?>>[
              for (final SubtitleDraftCue c in e.finalCues!) c.toJson(),
            ],
            'usage': e.usage.toJson(),
            // 这份 final 由哪个识别器的稿、有没有经过 AI 校对得来：先不校对跑一遍、
            // 再开 AI 跑同一集时，不能把不校对的结果当成已完成直接导出。
            'recognizer': recognizer.id,
            'proofread': aiConfig != null,
            // 用了哪份证据、有没有补歌词：证据变了 / 后装上歌词后端，旧 final 不算完成。
            'evidence': e.evidenceFingerprint,
            'lyrics': _lyricsEnabled,
            // 校对时有没有看画面：开关变了，旧 final 不算完成。
            if (e.frames) 'frames': true,
            if (!(aiConfig?.useGlossary ?? true)) 'glossary': false,
          }),
        );
        usage.addTally(e.usage);
      }
      report(
        VideoSubtitleStage.export,
        k / episodes.length,
        'exporting',
        videoPath: e.video,
        index: e.index,
      );
      // 纯歌曲短片：补上了正确歌词就当歌词字幕导出，没补上照旧跳过。
      results[e.index] =
          kinds[e.jobId] == SubtitleClipKind.song &&
              !e.finalCues!.any(isSubtitleLyricsCue)
          ? VideoSubtitleEpisodeResult(
              videoPath: e.video,
              status: VideoSubtitleEpisodeStatus.skippedSong,
              reason: 'short clip classified as song',
            )
          : await _export(e);
    }
    report(VideoSubtitleStage.export, 1, 'done');

    return VideoSubtitlePipelineResult(
      episodes: <VideoSubtitleEpisodeResult>[
        for (final VideoSubtitleEpisodeResult? r in results) r!,
      ],
      usage: usage,
      glossary: glossary,
      glossaryRegenerated: glossaryRegenerated,
      glossaryIdentityUnverified: glossaryBuild?.identityUnverified ?? false,
      glossaryHeardNames: glossaryBuild?.heardNames ?? const <String>[],
      glossaryMissingNames: glossaryBuild?.missingNames ?? const <String>[],
    );
  }

  /// 导出规则（同 `export_final.py`）：不足 3 行或 ≥60% 是 `♪` 不导出；目标已存在
  /// 且不是本管线写的就改写 `.asr.srt`；那个也存在且不是本管线写的就跳过。
  Future<VideoSubtitleEpisodeResult> _export(_Episode e) async {
    final List<SubtitleDraftCue> cues = List<SubtitleDraftCue>.of(e.finalCues!)
      ..sort(
        (SubtitleDraftCue a, SubtitleDraftCue b) =>
            a.startMs.compareTo(b.startMs),
      );
    // 换成了查到的正确歌词的行不算「只有 ♪ 的片段」：那是要导出的歌词字幕。
    final int lyrics = cues
        .where(
          (SubtitleDraftCue c) =>
              c.text.startsWith('♪') && !isSubtitleLyricsCue(c),
        )
        .length;
    if (cues.length < 3 || lyrics >= 0.6 * cues.length) {
      return VideoSubtitleEpisodeResult(
        videoPath: e.video,
        status: VideoSubtitleEpisodeStatus.skippedNoDialogue,
        reason: '${cues.length} lines, $lyrics lyric lines',
        cueCount: cues.length,
      );
    }
    final String srt = renderSubtitles(<SubtitleCue>[
      for (int i = 0; i < cues.length; i++)
        SubtitleCue(
          index: i + 1,
          startMs: cues[i].startMs,
          // 同基准：每条至少显示 0.3 s。
          endMs: cues[i].endMs < cues[i].startMs + 300
              ? cues[i].startMs + 300
              : cues[i].endMs,
          text: cues[i].text,
        ),
    ], SubtitleFormat.srt);
    final String target = subtitlePathFor(e.video);
    final String fallback = asrSubtitlePathFor(e.video);
    final String? path = !File(target).existsSync() || e.state.wrote(target)
        ? target
        : !File(fallback).existsSync() || e.state.wrote(fallback)
        ? fallback
        : null;
    if (path == null) {
      return VideoSubtitleEpisodeResult(
        videoPath: e.video,
        status: VideoSubtitleEpisodeStatus.skippedBothExist,
        reason:
            'both ${p.basename(target)} and ${p.basename(fallback)} '
            'exist and were not written by this pipeline',
        cueCount: cues.length,
      );
    }
    final List<int> bytes = utf8.encode(srt);
    await writeSubtitleJobFileAtomic(File(path), srt);
    e.state.exports[path] = sha1.convert(bytes).toString();
    // SRT 的归属记录先落盘：后面的 ASS 是可选阶段，它出任何问题都不能让
    // 「这份 SRT 是本管线写的」这条记录丢掉（丢了下次会把它当成别人的文件）。
    await e.state.save(e.dir);

    ({String path, String label})? styled;
    String? styledError;
    try {
      styled = await _exportStyled(e, cues, asAsr: path != target);
    } catch (error, stack) {
      styledError = 'styled ASS export failed: $error';
      fushiDebugPrint(
        '[VideoSubtitlePipeline] ${e.video}: $styledError\n$stack',
      );
    }
    final List<String> removed = <String>[];
    try {
      removed.addAll(await _removeStaleStyled(e, keep: styled?.path));
    } catch (error, stack) {
      final String message = 'stale styled ASS cleanup failed: $error';
      styledError = styledError == null ? message : '$styledError; $message';
      fushiDebugPrint('[VideoSubtitlePipeline] ${e.video}: $message\n$stack');
    }
    await e.state.save(e.dir);
    return VideoSubtitleEpisodeResult(
      videoPath: e.video,
      status: path == target
          ? VideoSubtitleEpisodeStatus.exported
          : VideoSubtitleEpisodeStatus.exportedAsAsr,
      outputPath: path,
      styledOutputPath: styled?.path,
      styleReference: styled?.label,
      styledError: styledError,
      removedOutputPaths: removed,
      cueCount: cues.length,
      evidenceLabels: <String>[
        for (final SubtitleEvidenceTrack t in e.evidence) t.label,
      ],
      gapFilledCount: e.gapFilledCount,
      lyricsCueCount: cues.where(isSubtitleLyricsCue).length,
    );
  }

  /// 证据的目标语言（[VideoSubtitleLanguage.tag]；自定义后缀不影响它）。
  String get _targetLanguage => language.tag;

  bool get _lyricsEnabled => ai != null && lyricsFinder != null;

  /// 本集证据：`evidence.json` 里来源身份与识别器都没变就复用，否则重收并落盘。
  /// 收集失败（含宿主 OCR 抛错）只记日志、当没有证据——证据只能让字幕更好；不完整
  /// （[SubtitleEvidenceIncomplete]）时用收到的部分、不落盘。
  ///
  /// [reuseCollected]：只重跑写法统一——用上次校对时的那份（[_saveProofreadEvidence]；加这份
  /// 记录之前的任务退回上次收好的），不看来源变没变。发起方是专名表页，给不出播放器里对照着的
  /// 字幕，按来源判会当成证据变了、把付过费的校对作废。
  Future<List<SubtitleEvidenceTrack>> _loadEvidence({
    required String video,
    required Directory dir,
    required List<SubtitleDraftCue> drafts,
    required _JobState state,
    required bool reuseCollected,
    required SubtitleCancelToken cancel,
    void Function(int done, int total)? onBurnedInProgress,
  }) async {
    final SubtitleEvidenceSource? source = evidence;
    if (source == null) return const <SubtitleEvidenceTrack>[];
    bool own(String path) => _isOwnOutput(video, state, path);
    final File cache = File(p.join(dir.path, VideoSubtitleJobFiles.evidence));
    try {
      if (reuseCollected) {
        final File used = File(
          p.join(dir.path, VideoSubtitleJobFiles.proofreadEvidence),
        );
        if (used.existsSync()) {
          try {
            final Object? decoded = jsonDecode(used.readAsStringSync());
            if (decoded is Map) {
              return decodeSubtitleEvidenceTracks(decoded['tracks']);
            }
          } on FormatException {
            // 半截文件：退回上次收好的那份。
          }
        }
      }
      final String key = sha1
          .convert(
            utf8.encode(
              'v$kSubtitleEvidenceCollectVersion\n'
              '${recognizer.id}\n$_targetLanguage\n'
              '${await source.sourceKey(video, isOwnOutput: own)}',
            ),
          )
          .toString();
      if (cache.existsSync()) {
        try {
          final Object? decoded = jsonDecode(cache.readAsStringSync());
          if (decoded is Map && (reuseCollected || decoded['key'] == key)) {
            return decodeSubtitleEvidenceTracks(decoded['tracks']);
          }
        } on FormatException {
          // 半截文件：重收。
        }
      }
      final List<SubtitleEvidenceTrack> tracks;
      try {
        tracks = await source.load(
          SubtitleEvidenceLoadRequest(
            videoPath: video,
            drafts: drafts,
            isOwnOutput: own,
            targetLanguage: _targetLanguage,
            cancel: cancel,
            onBurnedInProgress: onBurnedInProgress,
          ),
        );
      } on SubtitleEvidenceIncomplete catch (e) {
        // 某个来源读失败：这次用收到的部分，不落盘，下次重收。
        fushiDebugPrint(
          '[VideoSubtitlePipeline] $video: evidence incomplete, not cached: '
          '${e.reason}',
        );
        return e.tracks;
      }
      await writeSubtitleJobFileAtomic(
        cache,
        jsonEncode(<String, Object?>{
          'key': key,
          'tracks': encodeSubtitleEvidenceTracks(tracks),
        }),
      );
      return tracks;
    } on SubtitlePipelineCancelled {
      rethrow;
    } catch (error, stack) {
      fushiDebugPrint(
        '[VideoSubtitlePipeline] $video: evidence failed: $error\n$stack',
      );
      return const <SubtitleEvidenceTrack>[];
    }
  }

  /// 记下这次 AI 校对用的证据（没按语言筛过的整份），供「只重跑写法统一」沿用。
  Future<void> _saveProofreadEvidence(
    Directory dir,
    List<SubtitleEvidenceTrack> tracks,
  ) => writeSubtitleJobFileAtomic(
    File(p.join(dir.path, VideoSubtitleJobFiles.proofreadEvidence)),
    jsonEncode(<String, Object?>{
      'tracks': encodeSubtitleEvidenceTracks(tracks),
    }),
  );

  /// 删掉本管线以前写过、这一轮不再导出的 ASS（[keep] 是本轮导出的那份，没出为
  /// null）：参考没了 / ASS 阶段失败时旧 `.ass` 和新 SRT 内容对不上，留着播放器
  /// 会继续加载过期字幕。只删内容仍是本管线所写的（[_JobState.wrote]）；用户改过
  /// 的不动。文件已不在的只清记录。返回删掉的路径。
  Future<List<String>> _removeStaleStyled(
    _Episode e, {
    required String? keep,
  }) async {
    final List<String> removed = <String>[];
    for (final String candidate in <String>[
      styledSubtitlePathFor(e.video),
      asrStyledSubtitlePathFor(e.video),
    ]) {
      if (keep != null && p.equals(candidate, keep)) continue;
      if (!e.state.exports.containsKey(candidate)) continue;
      final File f = File(candidate);
      if (e.state.wrote(candidate)) {
        await f.delete();
        e.state.exports.remove(candidate);
        removed.add(candidate);
      } else if (!await f.exists()) {
        e.state.exports.remove(candidate);
      }
    }
    return removed;
  }

  /// 有样式参考时按参考导出 ASS（与 SRT 同一套占位规则：目标被别人的文件占着就
  /// 改写 `.asr.ass`，那个也被占就不写）。SRT 已经落到 `.asr` 退路时 ASS 也只写退路，
  /// 两份产物保持同名配对。没有参考 / 写不了返回 null。
  Future<({String path, String label})?> _exportStyled(
    _Episode e,
    List<SubtitleDraftCue> cues, {
    required bool asAsr,
  }) async {
    final SubtitleStyleReferenceLoader? load = styleReference;
    if (load == null) return null;
    final AssStyleReference? reference = await load(
      e.video,
      // 只排除本管线的产物；用户自己放的（或改过本管线输出的）`.ja.ass` 照样能当参考。
      isOwnOutput: (String path) => _isOwnOutput(e.video, e.state, path),
    );
    if (reference == null) return null;
    final String target = styledSubtitlePathFor(e.video);
    final String fallback = asrStyledSubtitlePathFor(e.video);
    bool free(String path) => !File(path).existsSync() || e.state.wrote(path);
    final String? path = !asAsr && free(target)
        ? target
        : free(fallback)
        ? fallback
        : null;
    if (path == null) return null;
    final String ass = renderAssWithReferenceStyle(
      cues: <AssStyledCue>[
        for (final SubtitleDraftCue c in cues)
          AssStyledCue(
            startMs: c.startMs,
            endMs: c.endMs < c.startMs + 300 ? c.startMs + 300 : c.endMs,
            text: c.text,
            // 逐字时间按 cue 的**原始**时长算（token 偏移相对原起点）；上面的
            // 300 ms 下限只拉长显示，扫光唱完后停在全亮。
            charTimes: _cueCharTimes(c),
            lyricsHint: isSubtitleLyricsCue(c) || _lyricsMark.hasMatch(c.text),
          ),
      ],
      reference: reference,
    );
    await writeSubtitleJobFileAtomic(File(path), ass);
    e.state.exports[path] = sha1.convert(utf8.encode(ass)).toString();
    return (path: path, label: reference.label);
  }

  static final RegExp _lyricsMark = RegExp(r'^[\s　]*[♪♫♬]');

  /// 草稿行的逐字时间（来自日语音频的 ASR 逐 token 时间）；没有 token 时间、或校对
  /// 后的文字与识别原文对不上（歌词被整段替换等）时为 null。
  static List<AssCharTime>? _cueCharTimes(SubtitleDraftCue c) {
    final AsrCueTokenTiming? timing = c.tokenTiming;
    if (timing == null || c.endMs <= c.startMs) return null;
    return subtitleCueCharTimes(
      timing,
      SubtitleCue(index: 1, startMs: c.startMs, endMs: c.endMs, text: c.text),
    );
  }

  static List<SubtitleDraftCue>? _readCues(File f) {
    if (!f.existsSync()) return null;
    try {
      return decodeSubtitleDraftCues(f.readAsStringSync());
    } on FormatException {
      return null;
    }
  }

  /// 读 `final.json`；不是同一识别器、同一校对开关产出的（或旧格式没记这两项）
  /// 当作没有——重做拆分与导出很便宜，校对的批缓存仍在 `proofread/` 里。
  static _FinalCues? _readFinal(
    File f, {
    required String recognizerId,
    required bool proofread,
    required String evidence,
    required bool lyrics,
    required bool frames,
    required bool glossary,
  }) {
    if (!f.existsSync()) return null;
    try {
      final Object? decoded = jsonDecode(f.readAsStringSync());
      if (decoded is! Map) return null;
      // 改版前的 final 没记证据 / 歌词 / 画面：按「无证据、无歌词、没看画面」认，免得
      // 升级后整季重做。
      if (decoded['recognizer'] != recognizerId ||
          decoded['proofread'] != proofread ||
          (decoded['evidence'] ?? '') != evidence ||
          (decoded['lyrics'] ?? false) != lyrics ||
          (decoded['frames'] ?? false) != frames ||
          (decoded['glossary'] ?? true) != glossary) {
        return null;
      }
      final Object? u = decoded['usage'];
      return _FinalCues(
        cues: decodeSubtitleDraftCues(f.readAsStringSync()),
        usage: u is Map
            ? SubtitleAiUsageTally.fromJson(u.cast<String, Object?>())
            : SubtitleAiUsageTally(),
      );
    } on FormatException {
      return null;
    }
  }
}

class _FinalCues {
  const _FinalCues({required this.cues, required this.usage});

  final List<SubtitleDraftCue> cues;
  final SubtitleAiUsageTally usage;
}

/// 管线内部的一集。
class _Episode {
  _Episode({
    required this.index,
    required this.video,
    required this.dir,
    required this.drafts,
    required this.state,
    required this.evidence,
    required this.evidenceFingerprint,
    required this.frames,
    this.evidenceIndex,
    this.gapFilledCount = 0,
  });

  final int index;
  final String video;
  final Directory dir;

  /// 识别稿（已经过缺口补齐）。
  final List<SubtitleDraftCue> drafts;
  final _JobState state;

  /// 本集证据轨与索引（没有证据时索引为空）。
  final List<SubtitleEvidenceTrack> evidence;
  final SubtitleEvidenceIndex? evidenceIndex;

  /// [evidence] 的指纹（[subtitleEvidenceFingerprint]）：这一次运行实际用的那份。
  final String evidenceFingerprint;

  /// 本集校对带不带画面参考。
  final bool frames;
  final int gapFilledCount;

  /// S3/S4 之后、拆分之前。
  List<SubtitleDraftCue>? workingCues;

  /// 拆分之后（= `final.json`）。
  List<SubtitleDraftCue>? finalCues;

  /// 这一集 S3 + S4 的用量（写进 `final.json`）。
  final SubtitleAiUsageTally usage = SubtitleAiUsageTally();

  File get finalFile => File(p.join(dir.path, VideoSubtitleJobFiles.finalCues));

  /// 任务 id（= 任务目录名），也是歌曲判定缓存的键。
  String get jobId => p.basename(dir.path);

  bool get isShort =>
      (state.durationMs ?? 0) > 0 && state.durationMs! < kSubtitleShortClipMs;
}

/// `state.json`：视频路径、识别器、时长，以及本管线写过哪些字幕（路径 → 内容 sha1，
/// 用来认「这个已存在的字幕是不是我写的」）。
class _JobState {
  _JobState();

  factory _JobState.load(Directory dir) {
    final File f = File(p.join(dir.path, VideoSubtitleJobFiles.state));
    final _JobState s = _JobState();
    if (!f.existsSync()) return s;
    try {
      final Object? decoded = jsonDecode(f.readAsStringSync());
      if (decoded is! Map) return s;
      s
        ..videoPath = decoded['videoPath'] as String?
        ..recognizerId = decoded['recognizer'] as String?
        ..durationMs = (decoded['durationMs'] as num?)?.round()
        ..evidenceFingerprint = decoded['evidence'] as String?
        ..audioStream = (decoded['audioStream'] as num?)?.round()
        ..frames = decoded['frames'] as bool?
        ..settingKey = decoded['settingKey'] as String? ?? ''
        ..otherSubtitles = decoded['otherSubtitles'] as bool?
        ..useGlossary = decoded['glossary'] as bool?;
      final Object? exports = decoded['exports'];
      if (exports is Map) {
        exports.forEach((Object? k, Object? v) {
          if (k is String && v is String) s.exports[k] = v;
        });
      }
    } on FormatException {
      return _JobState();
    }
    return s;
  }

  String? videoPath;
  String? recognizerId;
  int? durationMs;

  /// 识别稿用的音轨（全局流序号）；null = 按识别语言挑的那条（改版前的任务同此）。
  int? audioStream;

  /// 上一次 S3 用的证据指纹（[subtitleEvidenceFingerprint]；空 = 无证据）。
  String? evidenceFingerprint;

  /// 上一次 S3 有没有带画面参考（null = 改版前的任务 / 没开过 AI，按没带认）。
  bool? frames;
  String settingKey = '';

  /// 上一次 S3 有没有对照其它语言字幕（null = 加开关之前的任务，那时恒用）。只供「只重跑
  /// 写法统一」逐集沿用；校对缓存作不作废由 [evidenceFingerprint] 判。
  bool? otherSubtitles;

  /// 上一次 S3 有没有用专名表（null = 加开关之前的任务，那时恒用）。
  bool? useGlossary;
  final Map<String, String> exports = <String, String>{};

  /// [path] 现在的内容是不是本管线上次写进去的那份。
  bool wrote(String path) {
    final String? recorded = exports[path];
    final File f = File(path);
    if (recorded == null || !f.existsSync()) return false;
    return sha1.convert(f.readAsBytesSync()).toString() == recorded;
  }

  Future<void> save(Directory dir) => writeSubtitleJobFileAtomic(
    File(p.join(dir.path, VideoSubtitleJobFiles.state)),
    const JsonEncoder.withIndent(' ').convert(<String, Object?>{
      'writer': kVideoSubtitlePipelineWriter,
      'videoPath': videoPath,
      'recognizer': recognizerId,
      'durationMs': durationMs,
      if (audioStream != null) 'audioStream': audioStream,
      if (evidenceFingerprint != null) 'evidence': evidenceFingerprint,
      if (frames != null) 'frames': frames,
      if (settingKey.isNotEmpty) 'settingKey': settingKey,
      if (otherSubtitles != null) 'otherSubtitles': otherSubtitles,
      if (useGlossary != null) 'glossary': useGlossary,
      'exports': exports,
    }),
  );
}

// ---------------------------------------------------------------------------
// 费用预估
// ---------------------------------------------------------------------------

/// S3 输入 token / 提示词字符。标定：基准《sin 七つの大罪》43 段 134 批，按本仓
/// [buildProofreadBatchPrompt] 的格式重建提示词共 889,857 字符，实计 1,587,877
/// 输入 token（未缓存 + 缓存写入 + 缓存读取），1.78。基准走的是 Claude CLI，每次
/// 调用还带 CLI 自己的系统提示，所以 API 直连时这个系数偏高——预估宁可偏贵。
const double kSubtitleProofreadInputTokensPerChar = 1.78;

/// S3 输出 token / 回复字符（同一次实跑：重建回复 87,068 字符，实计 124,189 输出
/// token，1.43）。回复按每行都改的上限估（`<id><TAB><正文>`）：实际只写要改的行，
/// 输出远少于此——预估宁可偏贵。
const double kSubtitleProofreadOutputTokensPerChar = 1.43;

/// 费用预估结果（只含 S3；S0 每作品一次、S4 只送可疑行，量级都远小于 S3）。
class SubtitleProofreadCostEstimate {
  const SubtitleProofreadCostEstimate({
    required this.batches,
    required this.promptChars,
    required this.inputTokens,
    required this.outputTokens,
    this.frames = 0,
  });

  final int batches;
  final int promptChars;

  /// 画面参考要发的图片张数（没开 = 0）；它们的 token 已算进 [inputTokens]。
  final int frames;

  /// 全部输入 token（未区分缓存：缓存命中率取决于提供商与是否开了提示缓存）。
  final int inputTokens;
  final int outputTokens;
}

/// 按待校对的字幕稿估 S3 的输入 / 输出 token：逐批重建真实提示词量字符，再乘标定
/// 系数。[glossary] 为 null 时按 [assumedGlossaryEntries] 条、每条 40 字估专名表。
/// [frames] = 开了画面参考：按 [planSubtitleReferenceFrames] 实际会取的张数、每张
/// [kSubtitleReferenceFrameTokens] 个输入 token 加进去。
SubtitleProofreadCostEstimate estimateSubtitleProofreadCost({
  required List<List<SubtitleDraftCue>> episodes,
  String title = '',
  SubtitleGlossary? glossary,
  int assumedGlossaryEntries = 40,
  int batchSize = 30,
  VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
  bool frames = false,
}) {
  final String glossaryText = glossary == null
      ? List<String>.filled(assumedGlossaryEntries, '人' * 40).join('\n')
      : formatGlossaryForProofread(glossary, language: language);
  int batches = 0;
  int promptChars = 0;
  int replyChars = 0;
  int frameCount = 0;
  for (final List<SubtitleDraftCue> cues in episodes) {
    for (int lo = 0; lo < cues.length; lo += batchSize) {
      final int hi = lo + batchSize > cues.length
          ? cues.length
          : lo + batchSize;
      batches++;
      if (frames) {
        frameCount += planSubtitleReferenceFrames(cues, lo, hi).length;
      }
      promptChars += buildProofreadBatchPrompt(
        cues: cues,
        lo: lo,
        hi: hi,
        title: title,
        glossaryText: glossaryText,
        language: language,
      ).runes.length;
      for (int i = lo; i < hi; i++) {
        replyChars += '$i'.length + 8 + cues[i].text.runes.length;
      }
    }
  }
  return SubtitleProofreadCostEstimate(
    batches: batches,
    promptChars: promptChars,
    inputTokens:
        (promptChars * kSubtitleProofreadInputTokensPerChar).round() +
        frameCount * kSubtitleReferenceFrameTokens,
    outputTokens: (replyChars * kSubtitleProofreadOutputTokensPerChar).round(),
    frames: frameCount,
  );
}
