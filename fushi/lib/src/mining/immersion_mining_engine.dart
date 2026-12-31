import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_anki/fushi_anki.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/utils/misc/card_screenshot_downsampler.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart';
import 'package:fushi_engine/utils/misc/snapshot_audio_coverage.dart';
import 'package:fushi_engine/utils/misc/synchronized_video_exporter.dart';
import 'package:fushi_engine/media/video/video_clip_exporter.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/image_mosaic.dart';
import 'package:fushi_engine/mining/immersion_mining_request.dart';
import 'package:fushi_engine/mining/sentence_audio_source.dart';
import 'package:fushi/src/mining/mining_image_mode_target.dart';
import 'package:fushi/src/mining/omitted_mining_media.dart';
import 'package:fushi/src/mining/serial_job_queue.dart';

/// 制卡静图格式 → 降采样器的编码枚举（两层各自的词汇，在此处一次性对齐）。
CardScreenshotEncoding cardScreenshotEncodingFor(MiningStillFormat format) =>
    switch (format) {
      MiningStillFormat.jpg => CardScreenshotEncoding.jpeg,
      MiningStillFormat.png => CardScreenshotEncoding.png,
    };

/// [bytes] 实际是哪种静图格式（魔数嗅探），认不出时用 [fallback]。
///
/// [fallback] **必须由调用点显式给**，不能定一个「通用默认」：认不出只发生在降采样解码
/// 失败、原样返回入参的路径上，此时唯一可靠的信息是**这条链的入参本来是什么格式**，而
/// 各链并不相同——视频侧当前解码帧来自 media_kit 的 `image/jpeg`，gal 侧来自窗口抓图的
/// PNG。给它一个统一默认，就等于在其中一条链上写出「扩展名与字节不符」的卡（Anki 按扩展
/// 名判 MIME → 封面不显示），而且是只在解码失败时才现形的那种。
MiningStillFormat stillFormatOfBytes(
  Uint8List bytes, {
  required MiningStillFormat fallback,
}) => switch (cardScreenshotEncodingOf(bytes)) {
  CardScreenshotEncoding.png => MiningStillFormat.png,
  CardScreenshotEncoding.jpeg => MiningStillFormat.jpg,
  null => fallback,
};

/// 外部给定封面字节的落盘文件名：**扩展名跟随实际字节**，其余部分保留调用方给的名字
/// （`netflix_frame` / `external_window` / `netflix_shot` 这些名字是「这张图哪来的」的
/// 线索，媒体库里一眼能认，不该被格式归一化抹掉）。
///
/// 只有嗅探出是 JPEG/PNG 时才换扩展名；动图字节（GIF/WebP/AVIF）原样用调用方给的名字
/// —— 它们的格式由动图那根轴负责，此处不得插手。[name] 为 null 时沿用历史默认
/// `immersion_cover.gif`，但静图字节会把它改成对应的静图扩展名（`.gif` 里装 JPEG 同样
/// 是 Anki 判 MIME 判错的那种卡）。
String providedCoverFileName(String? name, Uint8List bytes) {
  final CardScreenshotEncoding? actual = cardScreenshotEncodingOf(bytes);
  final String fallback = name ?? 'immersion_cover.gif';
  if (actual == null) return fallback;
  final String extension = switch (actual) {
    CardScreenshotEncoding.jpeg => MiningStillFormat.jpg.fileExtension,
    CardScreenshotEncoding.png => MiningStillFormat.png.fileExtension,
  };
  final int dot = fallback.lastIndexOf('.');
  final String stem = dot <= 0 ? fallback : fallback.substring(0, dot);
  return '$stem.$extension';
}

/// 注入式抽取器（默认指向 desktop_audio_clipper.dart 真身，测试注入假件）。逐参对齐真身。
typedef GifExtractor =
    Future<String?> Function({
      required String inputPath,
      required int startMs,
      required int endMs,
      required String outputPath,
      int fps,
      int width,
      MiningAnimatedFormat format,
      bool diagnosticOnly,
      FfmpegFailureReporter? onFailure,
      String? tlsPinSha256,
      Map<String, String> httpHeaders,
    });
typedef AudioExtractor =
    Future<String?> Function({
      required String inputPath,
      required int startMs,
      required int endMs,
      required String outputPath,
      int? audioStreamIndex,
      int? audioStreamCount,
      FfmpegFailureReporter? onFailure,
      int audioChannels,
      String audioBitrate,
      String? tlsPinSha256,
      Map<String, String> httpHeaders,
      // 片段整体增益（dB）：[ImmersionMiningRequest.audioGainDb]，null = 原始电平。
      double? gainDb,
    });

/// 句子音频取中置声道前确认声道布局（默认 [probeAudioStreamChannelLayout]）。
typedef AudioChannelLayoutProbe =
    Future<({String? layout, int? channels})> Function({
      required String inputPath,
      required int audioStreamIndex,
      String? tlsPinSha256,
      Map<String, String> httpHeaders,
    });

/// 引擎没取到所选句子音频来源、已回退到整条当前音轨时的通知（调用方据此提示用户）。
typedef AudioSourceFallbackReporter =
    void Function(SentenceAudioFallbackReason reason);

/// 已裁音频从零读取；同源快路按视频的时间窗与选定音轨一次导出。
typedef SynchronizedVideoExtractor =
    Future<VideoClipExportResult> Function({
      required String videoPath,
      required String audioPath,
      int audioStartMs,
      int audioStreamIndex,
      int audioChannels,
      required int startMs,
      required int endMs,
      required String outputPath,
      required String? tlsPinSha256,
      required Map<String, String> httpHeaders,
      required MiningClipFormat format,
    });

/// 缓冲副本在 `[startMs, endMs)`（副本自己的时间轴）里的音轨是否完整，见
/// [cachedSnapshotAudioCoversWindow]。
typedef SnapshotAudioVerifier =
    Future<bool> Function({
      required String snapshotPath,
      required int startMs,
      required int endMs,
    });

typedef FrameExtractor =
    Future<String?> Function({
      required String inputPath,
      required String outputPath,
      double atSeconds,
      FfmpegFailureReporter? onFailure,
      String? tlsPinSha256,
      Map<String, String> httpHeaders,
      // BUG-2366：静图降级链与动图链同义——「首选格式失败」是预期内的编码器能力探测，
      // 不是 app 出错。真身 [extractVideoFrameViaFfmpeg] 早有这个参数，只是本 typedef
      // 以前没把它接出来，于是 [extractStillWithFallback] 无法告诉抽取层「这次失败别
      // 记进用户可见错误日志」。
      bool diagnosticOnly,
    });

/// TODO-1314（B5）：把远端 audio-only DASH 流物化到本地临时文件（yt-dlp 式 range 分片下载）
/// 的注入点。默认指向 [materializeRemoteAudioViaRangeDownload] 真身；测试注入假件。
typedef RemoteAudioMaterializer =
    Future<String?> Function({
      required String audioUrl,
      required String outputPath,
      FfmpegFailureReporter? onFailure,
    });

/// 动图抽取产物：文件路径 + **实际编码成的格式**。
///
/// 格式必须与路径一起带出来，不能让调用方按「用户选了什么」去拼文件名——
/// [extractAnimatedClipWithFallback] 内部会在首选格式编码失败时降级 GIF，两者可以不一致。
/// 按所选格式拼名就会写出 `netflix_clip.avif` 里装着 GIF 字节的卡：Anki 按扩展名判 MIME，
/// 图片直接显示不出来。与 galgame 侧的 `GalWindowAnimatedCapture` 同形。
typedef AnimatedClipExtraction = ({String path, MiningAnimatedFormat format});

/// 静图降级链的产出：路径 + **实际编成**的格式（可能已从 png 退回 jpg）。
/// 与 [AnimatedClipExtraction] 同形，理由见 [extractStillWithFallback]。
typedef StillFrameExtraction = ({String path, MiningStillFormat format});

/// 把 `[startMs, endMs)` 抽成动图，按 [format] 自己声明的降级链（[MiningAnimatedFormat
/// .encodeAttempts]）逐个尝试：首选用户所选格式，失败换 GIF 再试一次。
///
/// 这不是「重试掩盖症状」——两次调用的**参数不同**，第二次是能力降级：旧 ffmpeg-min / 旧
/// ffmpeg-kit 没有、而 Linux 系统 ffmpeg 或用户指定的外部 ffmpeg 可能没有 libsvtav1 /
/// libwebp 编码器（统一 FFmpeg 已含），首选格式会失败而 GIF 恒可用。降级只做一级。
///
/// **格式与编码参数成对**：每次尝试的 fps / 宽度 / 输出扩展名一律取自 `attempt` 自己
/// （[MiningAnimatedFormat.capFps] / [MiningAnimatedFormat.capWidth] /
/// [MiningAnimatedFormat.fileExtension]），绝不沿用上一次尝试的值。[compression] 的
/// `gifFps`/`gifWidth` 在顶格档是按**用户所选格式**解析出来的（AVIF = 24fps/1440px），
/// 原样转喂 GIF 就是 BUG-1039 复发。夹取对三种格式、四个档位一致（低档的有限值本就低于
/// 任何上限，代入后不变），不是「谁是特例」的分支。
///
/// [outputPathStem] 是**不含扩展名**的输出路径前缀，扩展名由每次尝试的格式补上（ffmpeg
/// 按扩展名选 muxer）。三条来路（app 内视频 / YouTube / Netflix 录制片段）共用本函数，
/// 不各持一份会漂开的循环。[extractor] 供测试注入。
///
/// 全部尝试都失败返回 null，调用方据此走各自的下一级降级（单帧截图等）。
Future<AnimatedClipExtraction?> extractAnimatedClipWithFallback({
  required MiningAnimatedFormat format,
  required String inputPath,
  required int startMs,
  required int endMs,
  required String outputPathStem,
  required MiningMediaCompression compression,
  GifExtractor extractor = extractClipGifViaFfmpeg,
  FfmpegFailureReporter? onFailure,
  String? tlsPinSha256,
  Map<String, String> httpHeaders = const {},
}) async {
  final List<MiningAnimatedFormat> attempts = format.encodeAttempts;
  for (final MiningAnimatedFormat attempt in attempts) {
    // 还有降级尝试在后面 → 这次失败是预期内的能力探测，只记诊断日志（否则捆绑
    // ffmpeg 缺编码器时，每制一张卡都往用户可见错误日志里塞一条「错误」）。
    final bool diagnostic = attempt != attempts.last;
    final String? out = await extractor(
      inputPath: inputPath,
      startMs: startMs,
      endMs: endMs,
      outputPath: '$outputPathStem.${attempt.fileExtension}',
      fps: attempt.capFps(compression.gifFps),
      width: attempt.capWidth(compression.gifWidth),
      format: attempt,
      diagnosticOnly: diagnostic,
      // BUG-2366：与 [extractStillWithFallback] 同一条规矩——「预期内」是**不向用户
      // 报告任何东西**。此处过去只压日志、照传 reporter，于是移动端（默认 AVIF，
      // 而自编 ffmpeg-kit 无 libsvtav1）每次都把 `Unknown encoder 'libsvtav1'` 送进
      // `firstCoverFailure`，再变成降级 toast 的理由或中止根因。
      onFailure: diagnostic ? null : onFailure,
      tlsPinSha256: tlsPinSha256,
      httpHeaders: httpHeaders,
    );
    if (out != null) return (path: out, format: attempt);
  }
  return null;
}

/// 静图一次编码尝试的执行体：给定 [attempt] 格式跑真正的抽帧，
/// [diagnosticOnly] 由 [extractStillWithFallback] 算好后下发。
///
/// 之所以是闭包而不是直接复用 [FrameExtractor]：两条静图链的抽取器形状本就不同
/// （录制片段那条必须额外下发 `decodeFromStart`，见 `ClipFrameExtractor` 的注释），
/// 硬合成一个 typedef 只会在调用点长出「这条传 null」的假参数。共用的是**控制流**，
/// 不是参数表。
typedef StillAttemptRunner =
    Future<String?> Function(
      MiningStillFormat attempt, {
      required bool diagnosticOnly,
      required FfmpegFailureReporter? onFailure,
    });

/// [MiningStillFormat.encodeAttempts] 的**唯一**执行点，与
/// [extractAnimatedClipWithFallback] 同构。
///
/// BUG-2366 的根因就在这条控制流原本没有被收口：静图降级链在
/// `ImmersionMiningEngine.tryStartFrame` 与 `transcodeClipToCapture` 里各写了一份
/// `for (attempt in encodeAttempts)` 循环，两份都漏了动图链早就有的那条规矩——
/// **非末次尝试的失败是编码器能力探测，不是错误**（`extractAnimatedClipWithFallback`
/// 的 `diagnosticOnly: attempt != attempts.last`）。
///
/// 于是在移动端这条必然命中：入库的自编 ffmpeg-kit 配方带 `--disable-zlib`，而
/// ffmpeg 的 png 编码器硬依赖 zlib（实测 libavcodec.so 的未定义符号里一条 `deflate*`
/// 都没有）——**Android/iOS 上 png 编码器根本没编进去**。用户把制卡静图格式选成 PNG
/// 后，每制一张卡都先跑一次注定失败的 ffmpeg，再退回 JPEG 成功出卡；封面没丢，但那次
/// 预期内的失败被原样写进了用户可见错误日志（同 BUG-1867 的形态）。
///
/// 收成一份后，「降级链怎么走」和「哪次失败算错误」只有一个答案，第三条静图链路
/// 也不可能再漂开。返回实际编成的格式，调用方据此让**文件扩展名跟随真实字节**
/// （见 [MiningStillFormat.fileExtension] 的注释：写出 `.png` 里装 JPEG 的卡会让
/// Anki 按扩展名判 MIME、封面不显示）。
///
/// 全部尝试都失败返回 null，调用方走各自的下一级降级。
Future<StillFrameExtraction?> extractStillWithFallback({
  required MiningStillFormat format,
  required StillAttemptRunner attempt,
  FfmpegFailureReporter? onFailure,
}) async {
  final List<MiningStillFormat> attempts = format.encodeAttempts;
  for (final MiningStillFormat candidate in attempts) {
    // 还有降级尝试在后面 → 这次失败是预期内的能力探测。
    final bool diagnostic = candidate != attempts.last;
    final String? out = await attempt(
      candidate,
      diagnosticOnly: diagnostic,
      // 「预期内」意味着**不向用户报告任何东西**，不只是不写错误日志。
      // `_reportFfmpegFailure`（desktop_audio_clipper.dart）是先无条件
      // `onFailure?.call(summary)`、再才按 diagnosticOnly 决定要不要落错误日志的：
      // 只压住日志、放任 onFailure，摘要照样经 `firstCoverFailure` 变成
      // 「封面已降级」toast 的理由（`lookup_mining.part.dart` 的
      // `card_cover_degraded_to_static`）与 [_withRootCause] 的中止根因——
      // 用户依旧会看到一条 `Unknown encoder 'png'`。所以 reporter 在这里一并掐掉。
      onFailure: diagnostic ? null : onFailure,
    );
    if (out != null) return (path: out, format: candidate);
  }
  return null;
}

/// BUG-1664：中止原因 = 症状 + 根因。[symptom] 是稳定的机器可读短语（既有调用方/测试
/// 按它断言，前缀不变 → Never break userspace），[rootCause] 是抽取层已经算好的精确
/// 摘要（ffmpeg 启动失败 / 非零退出 + stderr 等）。根因为空（真没抽取过，如 provided
/// 字节路径丢音轨）时原样返回症状，与旧行为逐字相同。
///
/// 截断到 [_kRootCauseMaxChars]：这串会经 `/api/mine` 的 `message` 一路走到浏览器
/// 扩展的 toast，ffmpeg 的 stderr 摘要可能很长，整段糊上去反而没人看。
String _withRootCause(String symptom, String? rootCause) {
  final String cause = rootCause?.trim() ?? '';
  if (cause.isEmpty) return symptom;
  final String clipped = cause.length > _kRootCauseMaxChars
      ? '${cause.substring(0, _kRootCauseMaxChars)}…'
      : cause;
  return '$symptom ($clipped)';
}

/// 见 [_withRootCause]：拼进中止原因的根因摘要上限。
const int _kRootCauseMaxChars = 300;

/// A media snapshot is already owned by Anki after import; cleanup must never
/// turn a successful note into an apparent failure (and invite duplicate notes).
Future<void> _cleanupSynchronizedVideo(Directory directory) =>
    _deleteDirectoryQuietly(directory, 'Anki.synchronizedVideo.cleanup');

/// 删一个制卡临时目录；失败只留诊断，不让已落好的卡变成「失败」（见上）。
Future<void> _deleteDirectoryQuietly(Directory directory, String tag) async {
  try {
    if (await directory.exists()) await directory.delete(recursive: true);
  } on FileSystemException catch (error) {
    engineLog.logDiagnostic(tag, error);
  }
}

/// 同时在抽媒体的制卡任务上限（video-30），按设备现算。抽取是 ffmpeg 重活（最高档
/// GIF / AVIF 单项数秒），远端流还可能断流卡到超时：只放一个，一张卡断流就挡住后面
/// 所有卡；不设限，连点十张就是十路 ffmpeg 与前台播放抢 CPU。
///
/// - 低内存模式：1（每路 ffmpeg 都要解码帧缓冲，用户明说了内存紧）；
/// - 移动端：8 核及以上 2 路，其余 1 路（前台还在解码播放，小核机两路 ffmpeg 会掉帧）；
/// - 桌面：12 核及以上 3 路，其余 2 路（两路让「一张卡住、下一张照常抽」成立）。
int resolveImmersionExtractionConcurrency({
  required bool isMobile,
  required bool lowMemoryMode,
  required int processors,
}) {
  if (lowMemoryMode) return 1;
  if (isMobile) return processors >= 8 ? 2 : 1;
  return processors >= 12 ? 3 : 2;
}

/// 一张抽好媒体、等着按入队顺序落卡的卡（[ImmersionMiningEngine._mineNow] 的产物）。
///
/// [aborted] 非空 = 抽取阶段就判定不建卡（缺音频、空壳卡、来源校验失败），直接把它
/// 当结果交回；否则 [request] / [context] 是落卡要的全部输入，媒体文件都在本任务
/// 私有的临时目录里。
class _PreparedCard {
  const _PreparedCard.aborted(ImmersionMiningResult this.aborted)
    : request = null,
      context = null,
      degradedToStill = false;

  const _PreparedCard.ready({
    required ImmersionMiningRequest this.request,
    required AnkiMiningContext this.context,
    required this.degradedToStill,
  }) : aborted = null;

  final ImmersionMiningResult? aborted;
  final ImmersionMiningRequest? request;
  final AnkiMiningContext? context;
  final bool degradedToStill;
}

/// 抽取阶段的结局：成功是「私有目录 + 抽好的卡」，失败是原始异常（落卡队列轮到它时
/// 原样抛给调用方）。抽取在点击当下就开跑、可能早于轮到它落卡就失败，所以失败必须先
/// 收成值，不能留成未处理的异步错误。
typedef _PrepareAttempt = ({
  ({Directory jobDir, _PreparedCard card})? prepared,
  AsyncError? failure,
});

/// 统一沉浸制卡引擎。降级阶梯与 `_mineVideoCard`（lookup_mining.part.dart L285-441）一致：
/// GIF 主 → 单帧降级 → 当前解码帧兜底；音频段；requireAudio 且缺音频则中止；组 context 落卡。
///
/// 媒体抽取全走「输入路径/URL + 毫秒」，绝不 seek/干扰前台播放器。
class ImmersionMiningEngine {
  ImmersionMiningEngine({
    GifExtractor? gifExtractor,
    AudioExtractor? audioExtractor,
    FrameExtractor? frameExtractor,
    RemoteAudioMaterializer? audioMaterializer,
    SynchronizedVideoExtractor? synchronizedVideoExtractor,
    SnapshotAudioVerifier? snapshotAudioVerifier,
    AudioExtractor? frontCenterAudioExtractor,
    AudioChannelLayoutProbe? channelLayoutProbe,
  }) : _gif = gifExtractor ?? extractClipGifViaFfmpeg,
       _audio = audioExtractor ?? extractAudioSegmentViaFfmpeg,
       _frontCenterAudio =
           frontCenterAudioExtractor ?? _extractFrontCenterAudio,
       _probeChannelLayout =
           channelLayoutProbe ?? probeAudioStreamChannelLayout,
       _frame = frameExtractor ?? extractVideoFrameViaFfmpeg,
       _materialize = audioMaterializer ?? _defaultAudioMaterializer,
       _synchronizedVideo =
           synchronizedVideoExtractor ?? _exportSynchronizedVideo,
       _snapshotAudioCovers =
           snapshotAudioVerifier ?? _defaultSnapshotAudioVerifier;

  final GifExtractor _gif;
  final AudioExtractor _audio;
  final FrameExtractor _frame;
  final RemoteAudioMaterializer _materialize;
  final SynchronizedVideoExtractor _synchronizedVideo;
  final SnapshotAudioVerifier _snapshotAudioCovers;

  /// 只取中置声道 FC 的句子音频抽取（反馈 pNF2ZL7Kfc）。与 [_audio] 分开注入：
  /// [AudioExtractor] 的既有假件不必为一个新参数全部改签名。
  final AudioExtractor _frontCenterAudio;
  final AudioChannelLayoutProbe _probeChannelLayout;

  static Future<String?> _extractFrontCenterAudio({
    required String inputPath,
    required int startMs,
    required int endMs,
    required String outputPath,
    int? audioStreamIndex,
    int? audioStreamCount,
    FfmpegFailureReporter? onFailure,
    int audioChannels = 1,
    String audioBitrate = '64k',
    String? tlsPinSha256,
    Map<String, String> httpHeaders = const <String, String>{},
    double? gainDb,
  }) => extractAudioSegmentViaFfmpeg(
    inputPath: inputPath,
    startMs: startMs,
    endMs: endMs,
    outputPath: outputPath,
    audioStreamIndex: audioStreamIndex,
    audioStreamCount: audioStreamCount,
    onFailure: onFailure,
    audioChannels: audioChannels,
    audioBitrate: audioBitrate,
    tlsPinSha256: tlsPinSha256,
    httpHeaders: httpHeaders,
    frontCenterOnly: true,
    gainDb: gainDb,
  );

  static Future<bool> _defaultSnapshotAudioVerifier({
    required String snapshotPath,
    required int startMs,
    required int endMs,
  }) => cachedSnapshotAudioCoversWindow(
    snapshotPath: snapshotPath,
    startMs: startMs,
    endMs: endMs,
  );

  static Future<VideoClipExportResult> _exportSynchronizedVideo({
    required String videoPath,
    required String audioPath,
    int audioStartMs = 0,
    int audioStreamIndex = 0,
    int audioChannels = 2,
    required int startMs,
    required int endMs,
    required String outputPath,
    required String? tlsPinSha256,
    required Map<String, String> httpHeaders,
    required MiningClipFormat format,
  }) => exportSynchronizedVideoClip(
    format: format,
    videoPath: videoPath,
    audioPath: audioPath,
    audioStartMs: audioStartMs,
    audioStreamIndex: audioStreamIndex,
    audioChannels: audioChannels,
    startMs: startMs,
    endMs: endMs,
    outputPath: outputPath,
    tlsPinSha256: tlsPinSha256,
    // BUG-2625：同步视频片段的两路输入（画面 = 远端流、声音 = 已裁好的本地文件）
    // 共用同一组防盗链头；本地那路由 `_isRemoteFfmpegInput` 自动忽略。
    headers: httpHeaders,
    audioHeaders: httpHeaders,
  );

  /// 所有沉浸制卡共享的**落卡**队列（BUG-1228 / video-30）。
  ///
  /// BUG-1228 当初把「抽 GIF/音频 → 上传 → add/update note」整笔串行，管三件事：固定
  /// 临时文件名的争用、AnkiConnect 单一 GUI 端点、换集后旧卡被新集数据污染。代价是一张
  /// 远端断流的卡（ffmpeg 等到超时）挡住后面所有卡的抽取。现在拆成两段：
  /// - **抽取**：每个任务一个私有临时目录（不再争同名文件），由 [_extractionSlots] 限
  ///   并发，点击当下即可开跑；
  /// - **落卡**：仍是这条进程级 FIFO，在 [mine] 被调用的那一刻同步入队，所以按点击顺序
  ///   提交、同一时刻只有一张卡在写 Anki。
  ///
  /// 换集污染靠的是入队时冻结请求（[ImmersionMiningRequest.frozen]）而不是串行，拆开后
  /// 不受影响。两条都是进程级而非页面级，本地 pushReplacement 或远端原地换集都不会丢掉
  /// 已入队任务。
  static final SerialJobQueue _sharedMiningQueue = SerialJobQueue();

  /// 抽取阶段的并发闸，见 [_sharedMiningQueue] 与
  /// [resolveImmersionExtractionConcurrency]。上限每次排名额时现算，低内存开关
  /// 即时生效。
  static final BoundedJobLimiter _extractionSlots = BoundedJobLimiter.dynamic(
    () => resolveImmersionExtractionConcurrency(
      isMobile: Platform.isAndroid || Platform.isIOS,
      lowMemoryMode: lowMemoryModeReader(),
      processors: Platform.numberOfProcessors,
    ),
  );

  /// 低内存模式的现读入口（[resolveImmersionExtractionConcurrency]）。引擎不持有
  /// AppModel，由 AppModel 初始化时接上；没接（单测 / 初始化前）按关着算。
  static bool Function() lowMemoryModeReader = _lowMemoryModeOff;

  static bool _lowMemoryModeOff() => false;

  /// 默认物化器：包一层 [materializeRemoteAudioViaRangeDownload]（补齐其额外可选参数）。
  static Future<String?> _defaultAudioMaterializer({
    required String audioUrl,
    required String outputPath,
    FfmpegFailureReporter? onFailure,
  }) => materializeRemoteAudioViaRangeDownload(
    audioUrl: audioUrl,
    outputPath: outputPath,
    onFailure: onFailure,
  );

  /// 纯函数：判断 [s] 是否为远端 http(s) 输入（audio-only DASH 分离流 URL）。
  static bool _isRemoteHttp(String s) =>
      s.startsWith('http://') || s.startsWith('https://');

  /// BUG-1205 — 封面与句子音频是两条**互不依赖**的 ffmpeg 抽取，历史实现串行 await
  /// （封面阶梯跑完才开始抽音频），耗时直接相加。用户把「图片/GIF 清晰度」调到最高档时
  /// GIF 单项就要数秒（BUG-1039 实测：4 秒区间 6 秒 / 7.7 MB），串行让整次制卡雪上加霜。
  /// 现在音频在封面阶梯**之前**启动、末尾才 await，两条重叠，总耗时 ≈ max 而非 sum。
  ///
  /// [onCoverFailure] / [onAudioFailure] 是 BUG-1205 的另一半：调用方过去靠 **onFailure
  /// 的调用顺序**区分「首个=GIF 失败、末个=音频失败」（lookup_mining.part.dart 的
  /// `gifFailure ??= summary`）。并行后顺序不再确定，靠顺序区分必然串味——故按**来源**
  /// 分流，语义由参数名承载而不是时序。[onFailure] 保留为「任一来源」的合流回调，既有
  /// 调用点（app_model 的 YouTube/Netflix、gal coordinator）零改动。
  Future<ImmersionMiningResult> mine(
    ImmersionMiningRequest req, {
    required MiningMediaCompression compression,
    required FutureOr<String> tempDir,
    required BaseAnkiRepository repo,
    FfmpegFailureReporter? onFailure,
    FfmpegFailureReporter? onCoverFailure,
    FfmpegFailureReporter? onAudioFailure,
    AudioSourceFallbackReporter? onAudioSourceFallback,
  }) {
    final ImmersionMiningRequest frozenRequest = req.frozen();
    // 副本 Future 在点击当下就开跑，轮到本任务前可能早已失败：当场接住，否则排队期间
    // 它就是一个未处理的异步错误。
    final Future<CachedMediaSnapshot?> pendingSnapshot = _guardSnapshot(
      frozenRequest.cachedMediaSnapshot,
    );
    // 词典媒体缓存同样在点击当下开写（见 [ImmersionMiningRequest.fieldsMediaReady]）：
    // 当场接住失败，轮到本任务时再原样抛出，本次制卡按失败结束。
    final Future<AsyncError?> fieldsMediaFailure = _settleFailure(
      frozenRequest.fieldsMediaReady,
    );
    // 抽取段：点击当下就开跑（受 [_extractionSlots] 限流），不等前面的卡落完。
    final Future<_PrepareAttempt> prepared =
        () async {
          // 落卡要从缓存读词典媒体字节：缓存写完之前不抽、不落。
          final AsyncError? mediaFailure = await fieldsMediaFailure;
          if (mediaFailure != null) {
            Error.throwWithStackTrace(
              mediaFailure.error,
              mediaFailure.stackTrace,
            );
          }
          final String baseTempDir = await tempDir;
          return _extractionSlots.run(
            () => _prepareInJobDirectory(
              frozenRequest,
              pendingSnapshot: pendingSnapshot,
              baseTempDir: baseTempDir,
              compression: compression,
              repo: repo,
              onFailure: onFailure,
              onCoverFailure: onCoverFailure,
              onAudioFailure: onAudioFailure,
              onAudioSourceFallback: onAudioSourceFallback,
            ),
          );
        }().then<_PrepareAttempt>(
          (({Directory jobDir, _PreparedCard card}) value) =>
              (prepared: value, failure: null),
          onError: (Object error, StackTrace stack) =>
              (prepared: null, failure: AsyncError(error, stack)),
        );
    // 落卡段：此刻同步入队，轮到它时等自己的抽取结果再写 Anki——按点击顺序提交。
    return _sharedMiningQueue.enqueueRethrowing<ImmersionMiningResult>(
      () async {
        final _PrepareAttempt attempt = await prepared;
        final AsyncError? failure = attempt.failure;
        if (failure != null) {
          Error.throwWithStackTrace(failure.error, failure.stackTrace);
        }
        final ({Directory jobDir, _PreparedCard card}) ready =
            attempt.prepared!;
        try {
          return ready.card.aborted ?? await _commit(ready.card, repo: repo);
        } finally {
          // 仓库在 mineEntry / 暂存返回前已把媒体拷走或上传（见 VideoMineQueue.stage、
          // PendingMiningAnkiRepository 的冻结契约），私有目录随落卡一起收掉。
          await _deleteDirectoryQuietly(
            ready.jobDir,
            'Anki.miningJobDir.cleanup',
          );
        }
      },
    );
  }

  /// 在 [baseTempDir] 下建本任务私有的临时目录并在其中抽好媒体。抽取抛错时目录当场
  /// 删掉再原样抛出；成功时目录交给落卡段，落完再删。
  Future<({Directory jobDir, _PreparedCard card})> _prepareInJobDirectory(
    ImmersionMiningRequest frozenRequest, {
    required Future<CachedMediaSnapshot?> pendingSnapshot,
    required String baseTempDir,
    required MiningMediaCompression compression,
    required BaseAnkiRepository repo,
    FfmpegFailureReporter? onFailure,
    FfmpegFailureReporter? onCoverFailure,
    FfmpegFailureReporter? onAudioFailure,
    AudioSourceFallbackReporter? onAudioSourceFallback,
  }) async {
    final Directory jobDir = await Directory(
      baseTempDir,
    ).createTemp('immersion_job_');
    try {
      final OmittedMiningMedia omitted = frozenRequest.sourceReviewMine != null
          // 回到出处改卡按出处笔记自己的类型渲染，这里不知道是哪一种：只认明确的选择。
          ? OmittedMiningMedia(
              cover: frozenRequest.omitCover,
              audioDeclined: frozenRequest.omitAudio,
              audioUnmapped: false,
            )
          : await resolveOmittedMiningMedia(
              repo: repo,
              fields: frozenRequest.fields,
              omitCover: frozenRequest.omitCover,
              omitAudio: frozenRequest.omitAudio,
              updateNote: frozenRequest.updateNote,
            );
      // 在线视频：播放器在点击当下把这句所在的缓冲落成了本地副本。拿到就对副本抽取
      // （本地 seek，毫秒级），副本抽不出来（中止）再走下面的远端抽取；副本用完即删。
      final CachedMediaSnapshot? snapshot = await pendingSnapshot;
      if (snapshot != null) {
        try {
          if (omitted.audio(inClip: frozenRequest.imageMode.isVideoClip) ||
              await _snapshotAudioUsable(frozenRequest, snapshot)) {
            final _PreparedCard local = await _mineNow(
              frozenRequest.withCachedSnapshot(snapshot),
              omitted: omitted,
              compression: compression,
              tempDir: jobDir.path,
              repo: repo,
              onFailure: onFailure,
              onCoverFailure: onCoverFailure,
              onAudioFailure: onAudioFailure,
              onAudioSourceFallback: onAudioSourceFallback,
            );
            if (local.aborted == null) return (jobDir: jobDir, card: local);
          }
        } finally {
          await _deleteQuietly(snapshot.path);
        }
      }
      // 远端输入的连接方式（经中继 / 放开 HLS 扩展名）在入队时才开始登记，构造
      // ffmpeg 参数前必须已经就位。
      await frozenRequest.mediaSourceRouteReady;
      final _PreparedCard card = await _mineNow(
        frozenRequest,
        omitted: omitted,
        compression: compression,
        tempDir: jobDir.path,
        repo: repo,
        onFailure: onFailure,
        onCoverFailure: onCoverFailure,
        onAudioFailure: onAudioFailure,
        onAudioSourceFallback: onAudioSourceFallback,
      );
      return (jobDir: jobDir, card: card);
    } catch (_) {
      await _deleteDirectoryQuietly(jobDir, 'Anki.miningJobDir.cleanup');
      rethrow;
    }
  }

  /// 落卡：把抽好的 [card] 交给对应的写入口（源复核 / 暂存 / 新建 / 覆写）。只在
  /// [_sharedMiningQueue] 里调用，同一时刻只有一张卡在写。
  Future<ImmersionMiningResult> _commit(
    _PreparedCard card, {
    required BaseAnkiRepository repo,
  }) async {
    final ImmersionMiningRequest req = card.request!;
    final AnkiMiningContext context = card.context!;
    final MineOutcome outcome = req.sourceReviewMine != null
        ? await req.sourceReviewMine!(
            rawPayloadJson: jsonEncode(req.fields),
            context: context,
          )
        // 看完再制卡：媒体已备好，先暂存、不落卡（见 [ImmersionMiningRequest.stageNote]）。
        : req.stageNote != null
        ? await req.stageNote!(
            rawPayloadJson: jsonEncode(req.fields),
            context: context,
          )
        : req.updateNote == null
        ? await repo.mineEntry(
            rawPayloadJson: jsonEncode(req.fields),
            context: context,
          )
        : await repo.updateMinedNote(
            note: req.updateNote!,
            rawPayloadJson: jsonEncode(req.fields),
            context: context,
          );
    return ImmersionMiningResult(
      aborted: false,
      outcome: outcome,
      degradedToStill: card.degradedToStill,
    );
  }

  /// 副本里这句的音轨是否完整；不完整就不用副本，回到远端抽取。
  ///
  /// libmpv 写副本时可能丢掉大半音频包却照样报成功（mkvmerge 封装的 Opus 等，见
  /// [cachedSnapshotAudioCoversWindow]），对这种副本抽取不会失败，只会抽出 0.2 秒、
  /// 断断续续的句子音频——「抽不出来才回远端」那条兜底接不住它，只能先看内容。
  /// 不要音频时调用方不问；没有时间窗时不必看。
  Future<bool> _snapshotAudioUsable(
    ImmersionMiningRequest req,
    CachedMediaSnapshot snapshot,
  ) async {
    if (!req.hasClipWindow) return true;
    final int startMs = req.clipStartMs - snapshot.zeroMs;
    final int endMs = req.clipEndMs - snapshot.zeroMs;
    final bool covered = await _snapshotAudioCovers(
      snapshotPath: snapshot.path,
      startMs: startMs,
      endMs: endMs,
    );
    if (!covered) {
      engineLog.logDiagnostic(
        'Anki.cachedSnapshot.audioIncomplete',
        'snapshot audio does not cover ${startMs}ms..${endMs}ms; '
            'falling back to the remote source',
      );
    }
    return covered;
  }

  /// 缓冲副本；落盘任何异常都当「没有副本」（回到远端抽取），不让它打断制卡。
  /// 错误处理在调用当下同步挂上（[Future.then] 的 onError），不等到出队。
  static Future<CachedMediaSnapshot?> _guardSnapshot(
    Future<CachedMediaSnapshot?>? pending,
  ) {
    if (pending == null) return Future<CachedMediaSnapshot?>.value();
    return pending.then((CachedMediaSnapshot? snapshot) {
      if (snapshot == null) return null;
      final File file = File(snapshot.path);
      if (!file.existsSync() || file.lengthSync() == 0) return null;
      return snapshot;
    }, onError: (Object _) => null);
  }

  /// 把 [pending] 的失败当场收成值（null = 成功 / 无需等待）。错误处理在调用当下
  /// 同步挂上，任务排队期间它先失败也不会成为未处理的异步错误。
  static Future<AsyncError?> _settleFailure(Future<void>? pending) {
    if (pending == null) return Future<AsyncError?>.value();
    return pending.then<AsyncError?>(
      (void _) => null,
      onError: (Object error, StackTrace stack) => AsyncError(error, stack),
    );
  }

  static Future<void> _deleteQuietly(String path) async {
    try {
      final File file = File(path);
      if (file.existsSync()) await file.delete();
    } catch (_) {}
  }

  Future<_PreparedCard> _mineNow(
    ImmersionMiningRequest req, {
    required OmittedMiningMedia omitted,
    required MiningMediaCompression compression,
    required String tempDir,
    required BaseAnkiRepository repo,
    FfmpegFailureReporter? onFailure,
    FfmpegFailureReporter? onCoverFailure,
    FfmpegFailureReporter? onAudioFailure,
    AudioSourceFallbackReporter? onAudioSourceFallback,
  }) async {
    String? coverPath;
    bool degradedToStill = false;
    // 来源链接可能要整份读一遍视频文件算指纹：与媒体抽取并行，组卡前才等。
    CardSourceLink? sourceLink = req.sourceLink;
    final Future<AsyncError?> sourceLinkFailure = _settleFailure(
      req.sourceLinkResolver?.call().then<void>(
        (CardSourceLink? link) => sourceLink = link,
      ),
    );
    // 同步片段要「可裁的视频 + 句子时间窗」，或外部已给好的片段文件（Netflix 录制）；
    // 两者都没有（无字幕 cue、浏览器只给截图）时按动图模式的阶梯降级（下方 switch 的
    // videoClip 分支），不中止也不声称同步——videoClip 是默认模式，拿不到画面的来源
    // 不能因此整张卡失败。
    // galgame（source: game）只会以「外部已给好的片段」进来（窗口录制 + 语音混流），
    // 它没有可裁的源（hasRange 恒 false），所以下面的判据自然只认 providedVideo。
    //
    // 模式按**目标模板**生效（[resolveTargetMiningImageMode]）：模板不原样渲染图片字段
    // 时同步片段卡什么都显示不出来，改走动图阶梯。外部已给好媒体字节的来源（Netflix
    // 录制、galgame 窗口录制）由产字节的一侧在录制前判过，这里不再改它的模式——片段
    // 已经录成了，事后改模式只会让同一个文件既当封面又当音频的契约错位。
    //
    // 高级制卡「不要音频」+「视频片段」：片段就是画面 + 句子声音一个文件，没有声音就
    // 没有片段可言。对话框会禁用这个组合，这里兜底按动图出（与模板不支持片段时同一
    // 降级目标），不出一个无声的「同步片段」；先降再判模板，省掉一次无用的模板探测。
    //
    // 高级制卡打了码（[ImmersionMiningRequest.coverMosaic]）：只出静态封面——动图 /
    // 片段改按「字幕开头」抽单帧（对话框打码时看的就是静帧）。
    final VideoMiningImageMode requestedMode =
        req.coverMosaic.isNotEmpty && !req.imageMode.isStill
        ? VideoMiningImageMode.subtitleStart
        : req.omitAudio && req.imageMode.isVideoClip
        ? VideoMiningImageMode.gif
        : req.imageMode;
    // 不要图片时模式无关紧要，同样不探测模板。
    final VideoMiningImageMode imageMode =
        req.providedCoverBytes == null && !omitted.cover
        ? await resolveTargetMiningImageMode(requestedMode, repo: repo)
        : requestedMode;
    final bool wantsSynchronizedVideo =
        !omitted.cover &&
        imageMode.isVideoClip &&
        (req.source == AnkiMiningSource.video ||
            req.source == AnkiMiningSource.game);
    final bool omitAudio = omitted.audio(inClip: wantsSynchronizedVideo);
    // 抽取用的是媒体文件自己的时间轴：缓冲副本的 0 点是播放器轴上的某一刻
    // （[ImmersionMiningRequest.mediaTimeOffsetMs]），远端流 / 本地文件为 0。
    // 卡面的 clip 窗（下方 AnkiMiningContext）仍写播放器轴原值。
    final int offsetMs = req.mediaTimeOffsetMs;
    final int extractStartMs = req.clipStartMs - offsetMs;
    final int extractEndMs = req.clipEndMs - offsetMs;

    // 按来源分流的两个上报口：各自先喂专属回调，再合流进 [onFailure]（保持既有语义）。
    // BUG-1664：两个上报口流经的**精确**失败摘要（含 `ffmpeg launch failed:
    // executable=ffmpeg; errorCode=2; message=No such file or directory`）过去只
    // 进调用方的诊断日志，中止却回一句常量 'required audio missing'——症状而非根因。
    // 结果：macOS/Linux 上没有 ffmpeg 时，浏览器扩展批量制卡整批失败，用户（和排查
    // 的人）只能看到「已处理 0 · 失败 N」，必须翻到沙盒容器里的 error_log.txt 才知道
    // 是缺 ffmpeg。这里就地留存**首个**摘要（首个最接近根因；后续多为它的连锁反应），
    // 供下方 abort 时并进 abortReason，让根因一路走到用户眼前。
    String? firstCoverFailure;
    String? firstAudioFailure;

    void reportCover(String summary) {
      firstCoverFailure ??= summary;
      onCoverFailure?.call(summary);
      onFailure?.call(summary);
    }

    void reportAudio(String summary) {
      firstAudioFailure ??= summary;
      onAudioFailure?.call(summary);
      onFailure?.call(summary);
    }

    // 用户明确不要图片时，外部给好的封面字节也不落盘（下面整条封面阶梯同样跳过）。
    if (req.providedCoverBytes != null && !omitted.cover) {
      // 外部已经给好封面字节的三条路（gal 窗口抓图、浏览器扩展的 2A 截图、Netflix 片段
      // 抽帧）过去在这里被逐字节写盘：格式是产字节那一侧定的，用户在设置里选的静图格式
      // 对它们完全不生效。这里按偏好归一化一次——**只换编码、不改尺寸**（那些字节大多
      // 已经降过采样，再压一遍是越权），动图字节（GIF/WebP/AVIF）由
      // [transcodeCardScreenshot] 的嗅探原样放行。
      final Uint8List provided = await transcodeCardScreenshotAsync(
        req.providedCoverBytes!,
        encoding: cardScreenshotEncodingFor(req.stillFormat),
        quality: compression.screenshotQuality,
      );
      coverPath = await _writeBytes(
        tempDir,
        providedCoverFileName(req.providedCoverName, provided),
        provided,
      );
    }

    // 远端输入登记时可能已被宿主换成更省的等价地址（HLS master → 选中的那一档
    // 变体，见 [ffmpegRemoteInputFor]）；本地路径与未登记的地址原样。
    final String? src = req.mediaSource == null
        ? null
        : ffmpegRemoteInputFor(req.mediaSource!);
    final bool providedVideo =
        wantsSynchronizedVideo &&
        coverPath != null &&
        isMiningClipPath(coverPath);
    // 可变：导出失败时降级成「动图 + 单独句子音频」，不再声称同步（见下方导出分支）。
    bool synchronizedVideo =
        wantsSynchronizedVideo && (providedVideo || req.hasRange);

    // 三种封面来源封成本地闭包（各自带前置守卫，源不可用即返 null）。三个 [VideoMiningImageMode]
    // 只是它们的不同优先级排列，把原来手写的三段 `if (coverPath == null && ...)` 阶梯归一成
    // 「一张优先级表」——GIF 模式排列与旧代码逐字等价（Never break userspace），静态模式只是
    // 换个排列且不置 degradedToStill（用户主动选静态图，非降级）。
    //
    // 抽字幕区间动图（GIF）到临时文件；无 src / 无区间 → null。
    Future<String?> tryGif() async {
      // `src != null` 已经把「有可裁的源」判掉了，这里只需再问窗几何。
      if (src == null || !req.hasClipWindow) return null;
      // 首选用户所选格式、失败降级 GIF 的那条链（含每次尝试重新夹取 fps/宽度/扩展名）
      // 收在 [extractAnimatedClipWithFallback] 里，与 Netflix 录制片段共用同一份实现。
      // GIF 也失败才轮到下面既有的单帧降级阶梯。
      final AnimatedClipExtraction? animated =
          await extractAnimatedClipWithFallback(
            format: req.animatedFormat,
            inputPath: src,
            startMs: extractStartMs,
            endMs: extractEndMs,
            outputPathStem: '$tempDir/immersion_clip',
            compression: compression,
            extractor: _gif,
            onFailure: reportCover,
            tlsPinSha256: req.mediaSourceTlsPinSha256,
            httpHeaders: req.mediaSourceHttpHeaders,
          );
      return animated?.path;
    }

    Future<StillFrameExtraction?> extractStartFrameFrom(
      String input, {
      required bool fallbackFollows,
    }) => extractStillWithFallback(
      format: req.stillFormat,
      // 后面还有一条流兜底时，这条失败不算封面失败（只留诊断日志）。
      onFailure: fallbackFollows ? null : reportCover,
      attempt:
          (
            MiningStillFormat attempt, {
            required bool diagnosticOnly,
            required FfmpegFailureReporter? onFailure,
          }) => _frame(
            inputPath: input,
            outputPath: '$tempDir/immersion_frame.${attempt.fileExtension}',
            // 静态帧锚点与音频窗起点分离：窗起点含用户头 padding，封面不该跟着往前。
            atSeconds: (req.stillFrameAnchorMs - offsetMs) / 1000.0,
            // 由收口原语决定这次尝试要不要报告（能力探测那次是 null）。
            onFailure: onFailure,
            tlsPinSha256: req.mediaSourceTlsPinSha256,
            httpHeaders: req.mediaSourceHttpHeaders,
            diagnosticOnly: diagnosticOnly || fallbackFollows,
          ),
    );

    // 静帧专用清晰流（[ImmersionMiningRequest.stillSource]）：按截图分辨率选的流通常比
    // 上限略大一档，抽到后缩到上限。没给 / 取不到 / 抽不出来都回 null，由调用方回落。
    Future<StillFrameExtraction?> extractFromStillSource() async {
      final Future<String?> Function()? resolve = req.stillSource;
      if (resolve == null) return null;
      final String? input;
      try {
        input = await resolve();
      } on Exception catch (e) {
        engineLog.logDiagnostic('Anki.stillSource.resolve', e);
        return null;
      }
      if (input == null || input == src) return null;
      final StillFrameExtraction? frame = await extractStartFrameFrom(
        input,
        fallbackFollows: true,
      );
      if (frame == null) return null;
      final Uint8List small = await downsampleCardScreenshotAsync(
        await File(frame.path).readAsBytes(),
        maxLongEdge: compression.screenshotMaxLongEdge,
        quality: compression.screenshotQuality,
        encoding: cardScreenshotEncodingFor(frame.format),
      );
      final String path = await _writeBytes(
        tempDir,
        providedCoverFileName(p.basename(frame.path), small),
        small,
      );
      return (path: path, format: frame.format);
    }

    // 抽字幕 cue 起始时间点的单帧；无 src / 无字幕时间窗 → null。
    //
    // BUG-3319：没有时间窗（无 cue，`0..0` 哨兵）就没有「字幕起点」可言。以前这里只判
    // `src != null`，于是图形字幕（PGS）制卡这类无锚点的请求在动图阶梯里把锚点 0 当真，
    // 抽出片头 0.000s 的黑帧当封面，并且因为它「成功」了，真正该用的当前帧兜底
    // （[tryCurrentFrame]）永远轮不到。与 [tryGif] 同一道窗几何判据。
    //
    // 输出扩展名由 [MiningStillFormat.fileExtension] 给（ffmpeg 按扩展名选 muxer/编码器）；
    // 首选格式失败按 [MiningStillFormat.encodeAttempts] 退回 JPEG 再抽一次——捆绑 ffmpeg
    // 缺 png 编码器时该丢的是这个格式，不是整张封面。
    Future<String?> tryStartFrame() async {
      if (src == null || !req.hasClipWindow) return null;
      final StillFrameExtraction? produced =
          await extractFromStillSource() ??
          await extractStartFrameFrom(src, fallbackFollows: false);
      final String? path = produced?.path;
      final MiningStillOverlay? overlay = req.stillOverlay;
      if (path == null || overlay == null) return path;
      final Uint8List? composed = await overlay(
        await File(path).readAsBytes(),
        currentFrame: false,
      );
      if (composed == null) return path;
      final Uint8List encoded = await transcodeCardScreenshotAsync(
        composed,
        encoding: cardScreenshotEncodingFor(req.stillFormat),
        quality: compression.screenshotQuality,
      );
      return _writeBytes(
        tempDir,
        providedCoverFileName('immersion_frame.jpg', encoded),
        encoded,
      );
    }

    // 当前解码帧（`controller.screenshot`，点词已自动暂停）→ 降采样写盘；无 stillFallback → null。
    Future<String?> tryCurrentFrame() async {
      if (req.stillFallback == null) return null;
      final Uint8List? shot = await req.stillFallback!();
      if (shot == null) return null;
      // BUG-933：降采样（decode/resize/encodeJpg）卸到后台 isolate，避免 1080p/4K
      // 截图的纯 Dart CPU 重活阻塞 UI 线程（制卡「未响应」根因之一）。
      final Uint8List? composed = await req.stillOverlay?.call(
        shot,
        currentFrame: true,
      );
      final Uint8List small = await downsampleCardScreenshotAsync(
        composed ?? shot,
        maxLongEdge: compression.screenshotMaxLongEdge,
        quality: compression.screenshotQuality,
        encoding: cardScreenshotEncodingFor(req.stillFormat),
      );
      // 扩展名跟随**实际字节**而非所选格式：降采样在解码失败时原样返回入参（media_kit 的
      // `image/jpeg`），按所选拼名会写出 `.png` 里装 JPEG 的卡，Anki 按扩展名判 MIME →
      // 封面不显示。同 Netflix 那条链对动图降级的处理（buildImmersionRequest）。
      // 兜底 jpg：这条链的入参是 media_kit `controller.screenshot` 的 `image/jpeg`，
      // 降采样解不开时原样返回的就是那份 JPEG 字节。
      final MiningStillFormat produced = stillFormatOfBytes(
        small,
        fallback: MiningStillFormat.jpg,
      );
      return _writeBytes(
        tempDir,
        'immersion_shot.${produced.fileExtension}',
        small,
      );
    }

    // BUG-1205 — 音频抽取与下面的封面阶梯**无任何数据依赖**，故在此先启动、末尾才
    // await：两条 ffmpeg 重叠跑，总耗时从「封面 + 音频」变成「max(封面, 音频)」。
    // 封面阶梯内部的优先级顺序（GIF → 起点帧 → 当前帧）完全不动——那才是真依赖。
    //
    // catchError 把异常暂存后照常在末尾重抛：不这样的话，封面阶梯若先抛出，这个已在
    // 途的 Future 就成了 unhandled async error（Flutter 下直接上报成崩溃）。暂存 +
    // 重抛保持与串行版逐字一致的抛出语义。
    //
    // 独立音频源与 [src] 同一口径取登记的替代地址（外挂音轨也经中继登记，是 HLS master
    // 时同样解析成选中的那一档，见 [ffmpegRemoteInputFor]）。
    final String? audioSrc = req.audioSource == null
        ? src
        : ffmpegRemoteInputFor(req.audioSource!);
    // 本地同源且音轨明确时，直接把原音轨与画面一起裁出，省掉 AAC 中间文件。
    // 未知默认轨仍交给原音频提取器选择；远端裁切、分离音频和外部音频保留原流程。
    final int? selectedAudio = resolveAudioMapIndex(
      audioStreamIndex: req.audioStreamIndex,
      audioStreamCount: req.audioStreamCount,
    );
    final bool directSourceAudio =
        synchronizedVideo &&
        !providedVideo &&
        req.source == AnkiMiningSource.video &&
        src != null &&
        File(src).isAbsolute &&
        req.providedAudioBytes == null &&
        req.audioSource == null &&
        req.remoteAudioClipper == null &&
        // 中置声道要经 `pan` 滤镜重编码，不能把原音轨直接搬进片段。
        !req.audioFrontCenter &&
        // 跟随播放音量（d7mXlstcv9）要经 `volume` 滤镜重编码，同理。
        buildFfmpegVolumeFilter(req.audioGainDb) == null &&
        (selectedAudio != null || req.audioStreamCount == 1);
    Object? audioError;
    StackTrace? audioStack;
    // 用户明确不要音频：不启动抽取（省一次 ffmpeg / 远端裁切），下方的无音频中止也
    // 不再适用。videoClip 已在上面降成动图，directSourceAudio 恒假。
    final Future<String?> audioFuture =
        (omitAudio || directSourceAudio
                ? Future<String?>.value(null)
                : providedVideo
                ? Future<String?>.value(coverPath)
                : _resolveAudioPath(
                    req,
                    compression: compression,
                    tempDir: tempDir,
                    audioSrc: audioSrc,
                    reportAudio: reportAudio,
                    onAudioSourceFallback: onAudioSourceFallback,
                  ))
            .catchError((Object e, StackTrace st) {
              audioError = e;
              audioStack = st;
              return null;
            });

    // 现状阶梯：GIF 主 → 起点单帧降级 → 当前帧兜底（逐字等价于旧三段 if）。
    // 同步片段导出失败时也走它（见下方），所以收成一个本地闭包。
    Future<void> runAnimatedLadder() async {
      coverPath = await tryGif();
      if (coverPath == null) {
        coverPath = await tryStartFrame();
        if (coverPath != null) degradedToStill = true;
      }
      if (coverPath == null) {
        coverPath = await tryCurrentFrame();
        // 无区间(无cue)截当前帧不算降级，不弹「降级为静态」OSD。
        if (coverPath != null) degradedToStill = req.hasRange;
      }
    }

    // 用户明确不要图片：整条封面阶梯（含当前帧截图兜底）都不跑。
    if (coverPath == null && !synchronizedVideo && !omitted.cover) {
      switch (imageMode) {
        case VideoMiningImageMode.gif:
        // 普通视频的同步模式已在外层分流；保留其他来源既有的动图降级阶梯。
        case VideoMiningImageMode.videoClip:
          await runAnimatedLadder();
        case VideoMiningImageMode.subtitleStart:
          // 用户选「字幕开头截图」：起点单帧优先，失败退当前帧。主动选静态图，非降级。
          // 无时间窗时 [tryStartFrame] 直接回 null，落到当前帧（BUG-3319）。
          coverPath = await tryStartFrame();
          coverPath ??= await tryCurrentFrame();
        case VideoMiningImageMode.currentFrame:
          // 用户选「制卡时截图」：当前解码帧优先，失败退起点单帧。主动选静态图，非降级。
          coverPath = await tryCurrentFrame();
          coverPath ??= await tryStartFrame();
      }
    }

    // BUG-1205：收割上面已并行跑完的音频抽取（异常在此重抛，语义与串行版一致）。
    String? audioPath = await audioFuture;
    if (audioError != null) {
      Error.throwWithStackTrace(audioError!, audioStack!);
    }

    if (synchronizedVideo && !providedVideo) {
      if (audioPath == null && !directSourceAudio) {
        return _PreparedCard.aborted(
          ImmersionMiningResult(
            aborted: true,
            abortReason: _withRootCause(
              'required audio missing',
              firstAudioFailure,
            ),
          ),
        );
      }
      // 导出成功时片段留在本任务私有目录里，随落卡后的整目录清理一起删。
      final Directory exportedVideoDir = await Directory(
        tempDir,
      ).createTemp('synced_video_');
      final VideoClipExportResult video;
      final String exportAudio = directSourceAudio ? src : audioPath!;
      try {
        // 首选格式编不出来（捆绑 ffmpeg 缺 VP9/Opus/AV1）按 encodeAttempts 降级，
        // 卡上扩展名跟随实际编成的格式。
        video = (await exportWithClipFormatFallback(
          format: req.clipFormat,
          outputStem: '${exportedVideoDir.path}/immersion_video',
          onDegrade: (MiningClipFormat failed, VideoClipExportResult r) =>
              engineLog.logDiagnostic(
                'Anki.synchronizedVideo.degrade',
                '${failed.wireName}: ${r.detail ?? r.failure?.name}',
              ),
          attempt: (MiningClipFormat format, String outputPath) =>
              _synchronizedVideo(
                videoPath: src!,
                audioPath: exportAudio,
                audioStartMs: directSourceAudio ? extractStartMs : 0,
                audioStreamIndex: directSourceAudio ? (selectedAudio ?? 0) : 0,
                audioChannels: directSourceAudio
                    ? compression.audioChannels
                    : 2,
                startMs: extractStartMs,
                endMs: extractEndMs,
                outputPath: outputPath,
                tlsPinSha256: req.mediaSourceTlsPinSha256,
                httpHeaders: req.mediaSourceHttpHeaders,
                format: format,
              ),
        )).result;
      } catch (_) {
        await _cleanupSynchronizedVideo(exportedVideoDir);
        rethrow;
      }
      if (!video.isSuccess) {
        await _cleanupSynchronizedVideo(exportedVideoDir);
        reportCover(video.detail ?? video.failure!.name);
        // 片段模式是默认值：源没有视频轨（纯音频文件）、远端流超时等导出失败时，退回
        // 动图模式的阶梯并保留已裁好的句子音频——照常出卡，但不声称同步。改默认之前这些
        // 卡走 gif 模式本来就能出，这里中止等于让它们整张失败。
        synchronizedVideo = false;
        // 快路失败才补裁句子音频，和既有封面降级同时进行。
        if (directSourceAudio) {
          final List<String?> fallback = await Future.wait<String?>([
            _resolveAudioPath(
              req,
              compression: compression,
              tempDir: tempDir,
              audioSrc: audioSrc,
              reportAudio: reportAudio,
              onAudioSourceFallback: onAudioSourceFallback,
            ),
            runAnimatedLadder().then((_) => null),
          ]);
          audioPath = fallback.first;
        } else {
          await runAnimatedLadder();
        }
      } else {
        coverPath = video.outputPath;
        audioPath = coverPath;
      }
    }

    // 高级制卡打码：静态封面落盘后在原图上打码。打码失败（解不开）就不要封面——
    // 用户打码就是不想让那块画面进卡，退回原图比没有图更糟。
    if (req.coverMosaic.isNotEmpty && coverPath != null && !synchronizedVideo) {
      coverPath = await _applyCoverMosaic(
        coverPath!,
        req.coverMosaic,
        tempDir: tempDir,
        jpegQuality: compression.screenshotQuality,
        reportCover: reportCover,
      );
    }

    // 媒体与来源都失败时先报来源：视频文件不在了，两样会一起坏。
    final AsyncError? linkFailure = await sourceLinkFailure;
    if (linkFailure != null) {
      return _PreparedCard.aborted(
        ImmersionMiningResult(
          aborted: true,
          abortReason:
              'Video source identity could not be verified: '
              '${linkFailure.error}',
        ),
      );
    }

    // TODO-1303：无音频中止——需要音频却最终没有音轨（不建无音频卡）。音频来自两条路：
    //   ① 区间抽取路径（[hasRange]，YouTube/本地视频）——抽取失败 → audioPath==null。
    //   ② provided 字节路径（Netflix 录制片段/后台软解，无 range 但有 providedCoverBytes）
    //      ——本应带 [providedAudioBytes] 却为空（转码/抓取丢音轨）→ audioPath==null。
    // 两条都要中止，回带原因供远端制卡写错误日志 + 回传诊断（BUG：制卡失败报成功）。
    // in-app 视频「无 cue」路径（requireAudio 默认 true、无 range、走 stillFallback、
    // providedCoverBytes==null）不落任一分支 → 不中止，仍出静帧卡（Never break userspace）。
    final bool viaProvidedBytes =
        req.providedCoverBytes != null && !req.hasRange;
    // 不要音频（用户选的，或没有字段要）时没有「缺」可言。
    if (req.requireAudio &&
        !omitAudio &&
        audioPath == null &&
        (req.hasRange || viaProvidedBytes)) {
      return _PreparedCard.aborted(
        ImmersionMiningResult(
          aborted: true,
          abortReason: _withRootCause(
            'required audio missing',
            firstAudioFailure,
          ),
        ),
      );
    }
    // TODO-1303：空壳卡兜底——既无封面又无音频（截图/GIF/音频全失败），不建卡。这正是
    // 「降级空壳卡仍报成功」的根：任何来源下都不该产出无媒体的卡。
    // 例外一：用户为这张卡把图片和音频**都**明确省略了（高级制卡出纯文本卡）——那是
    // 用户要的结果，不是降级。只省略其中一项而另一项没产出时照样中止：用户要的那份
    // 媒体失败了，不能悄悄落一张什么都没有的卡。
    // 例外二：有一份是因为卡片没有字段放它才没抽的。那张卡本来就不会有它，不能把
    // 「没抽」当成「抽取失败」来中止。
    final bool skippedUnmapped =
        omitted.cover != req.omitCover || omitAudio != req.omitAudio;
    if (coverPath == null &&
        audioPath == null &&
        !skippedUnmapped &&
        !(req.omitCover && req.omitAudio)) {
      // 封面与音频**都**没出来时，两条链的首个摘要通常是同一个根因（例如 ffmpeg 缺失
      // 会同时打死两条）。取封面优先只是取一个稳定顺序，null 时自动退到音频那条。
      return _PreparedCard.aborted(
        ImmersionMiningResult(
          aborted: true,
          abortReason: _withRootCause(
            'no cover and no audio produced',
            firstCoverFailure ?? firstAudioFailure,
          ),
        ),
      );
    }

    final AnkiMiningContext context = AnkiMiningContext(
      sourceLink: sourceLink,
      sentence: req.sentence,
      cueSentence: req.cueSentence,
      subtitleTracks: req.subtitleTracks?.withoutCues,
      documentTitle: req.documentTitle,
      sourceUrl: req.sourceUrl,
      coverPath: coverPath,
      sentenceAudioPath: audioPath,
      synchronizedVideo: synchronizedVideo,
      source: req.source,
      bookTitleTag: req.bookTitleTag,
      collectionTag: req.collectionTag,
      seriesTitle: req.seriesTitle,
      speechSubtitle: await req.speechSubtitle ?? false,
      // 片段时间窗（渲染 `{clip-timestamp}`）：原样透传，有效性不在这里判——
      // 唯一判据在 [AnkiHandlebarRenderer.formatClipTimestamp]（`end > start`，
      // 与 [ImmersionMiningRequest.hasClipWindow] 同语义——**不是** [hasRange]：后者还
      // 要求有可裁的源，Netflix 前台正是「有窗、无源」）。走本引擎但没有时间轴的来源
      // （galgame）两端恒是 0，
      // 到那里自然渲染成空串；书籍根本不进本引擎，见 AnkiMiningContext 的字段注释。
      clipStartMs: req.clipStartMs,
      clipEndMs: req.clipEndMs,
      subtitleTimings: AnkiHandlebarRenderer.encodeSubtitleTimings(
        req.subtitleTracks?.cues ?? const <SubtitleCueTiming>[],
        clipStartMs: req.providedClipWindow?.startMs ?? req.clipStartMs,
        clipEndMs: req.providedClipWindow?.endMs ?? req.clipEndMs,
      ),
    );

    return _PreparedCard.ready(
      request: req,
      context: context,
      degradedToStill: degradedToStill,
    );
  }

  /// BUG-1205 — 句子音频落地路径的解析，从 [mine] 内联体**原样**抽出（provided 字节 →
  /// 互联 host 端裁 → ffmpeg-over-URL，逐行不变），只为让它能作为一个 Future 与封面阶梯
  /// 并行。这里不做任何策略改动：所有既有优先级、回退和临时文件清理都保持原样。
  ///
  /// [audioSrc] 由调用方按「独立 audioSource（YouTube 分离音频流）优先，否则视频源」算好。
  Future<String?> _resolveAudioPath(
    ImmersionMiningRequest req, {
    required MiningMediaCompression compression,
    required String tempDir,
    required String? audioSrc,
    required FfmpegFailureReporter reportAudio,
    AudioSourceFallbackReporter? onAudioSourceFallback,
  }) async {
    String? audioPath;
    if (req.providedAudioBytes != null) {
      return _writeBytes(
        tempDir,
        req.providedAudioName ??
            'immersion_audio.${compression.audioFormat.extension}',
        req.providedAudioBytes!,
      );
    }
    // 同 tryGif：`audioSrc != null` 已判源，这里只问窗几何。
    if (audioSrc == null || !req.hasClipWindow) return null;

    // 反馈 pNF2ZL7Kfc：只取中置声道（人声）。取不到就落到下面整条音轨的现有流程，
    // 并告诉调用方回退了——绝不静默。
    if (req.audioFrontCenter) {
      final String? center = await _resolveFrontCenterAudio(
        req,
        compression: compression,
        tempDir: tempDir,
        audioSrc: audioSrc,
        onAudioSourceFallback: onAudioSourceFallback,
      );
      if (center != null) return center;
    }

    // BUG-1004：互联 host（LAN Fushi 库）远端流优先走 **host 端裁**——host 用本地文件裁好
    // 句子音频再经已鉴权/钉扎的下载通道回传，client 全程不用 ffmpeg 抓远端流，从根上绕开
    // 「client ffmpeg 打不开 host 自签 https / token 流」的整类失败（见 BUG-891 残余缺口：
    // 移动端自编 ffmpeg-kit 的 TLS pin 仍会因指纹缺失/URL 编码/网络脆弱而 I/O error）。命中
    // 远端 http(s) 源且注入了裁切器时先试；成功即用，返回 null（老 host 无 clipaudio 端点/
    // 网络失败）则落到下方现有 ffmpeg-over-URL 抽取（Never break userspace）。
    if (req.remoteAudioClipper != null && _isRemoteHttp(audioSrc)) {
      audioPath = await req.remoteAudioClipper!(
        startMs: req.clipStartMs,
        endMs: req.clipEndMs,
        // host 裁出的是 adts aac；命名 .aac 与内容一致（AnkiDroid/桌面直收）。
        outputPath: '$tempDir/immersion_audio_host.aac',
      );
    }
    // host 端裁未命中（非互联 host / 老 host 无 clipaudio 端点 / 裁切失败）时回退现有
    // ffmpeg-over-URL 抽取（YouTube 物化 + 直连 ffmpeg 抽取，含 BUG-891 的 tls pin）。
    if (audioPath != null) {
      return _finalizeLocalClip(
        req,
        clipPath: audioPath,
        compression: compression,
        tempDir: tempDir,
      );
    }

    // TODO-1314（B5）：audio-only DASH 分离流（req.audioSource 非空且为远端 http = YouTube
    // 分离音频轨）的 ffmpeg HTTP `-ss` seek 会被 googlevideo 限速 stall→120s 超时→无句子音频
    // （TODO-1301 曾用 muxed 绕行）。改为先用 yt-dlp 式 range 分片下载把整段音频物化到本地
    // 临时文件、再对**本地文件**裁——本地 seek 即时、无网络 stall，根治 audio-only 不可 seek，
    // 去掉对 muxed 的硬依赖。muxed 路径（audioSource==null → audioSrc==mediaSource，HTTP seek
    // 只下小段、效率更高）不走物化、保持不变。物化失败回退直接对 URL 裁（best-effort，不劣于旧）。
    String cutInput = audioSrc;
    String? materialized;
    // 判据是「这个源需不需要物化」而不是「有没有分离音轨」——见
    // [audioSourceNeedsRangeMaterialization]：`range=` 查询参数分片是 googlevideo 专属绕行，
    // 别的站点的分离音轨（bilibili 的 audio-only m4s 等）走进来会把同一个流反复下满
    // maxBytes；它们直接对 URL `-ss` 裁即可（实测 3 秒片段约 1 秒出）。
    if (audioSourceNeedsRangeMaterialization(req.audioSource)) {
      materialized = await _materialize(
        audioUrl: req.audioSource!,
        outputPath: '$tempDir/immersion_audio_src',
        onFailure: reportAudio,
      );
      if (materialized != null) cutInput = materialized;
    }
    // 缓冲副本的时间轴偏移只作用于 [ImmersionMiningRequest.mediaSource] 自己；
    // 独立音频源（YouTube 分离音轨）与副本互斥（有它就不落副本），偏移恒 0。
    final int audioOffsetMs = req.audioSource == null
        ? req.mediaTimeOffsetMs
        : 0;
    audioPath = await _audio(
      inputPath: cutInput,
      startMs: req.clipStartMs - audioOffsetMs,
      endMs: req.clipEndMs - audioOffsetMs,
      outputPath:
          '$tempDir/immersion_audio.${compression.audioFormat.extension}',
      audioStreamIndex: req.audioStreamIndex,
      audioStreamCount: req.audioStreamCount,
      audioChannels: compression.audioChannels,
      audioBitrate: compression.audioBitrate,
      onFailure: reportAudio,
      // BUG-891：cutInput 若是物化后的本地文件（YouTube）pin 被 buildFfmpegRemoteInputArgs
      // 的远端判定忽略；Fushi muxed 时 cutInput 是远端 https host，pin 生效。
      tlsPinSha256: req.mediaSourceTlsPinSha256,
      httpHeaders: req.mediaSourceHttpHeaders,
      gainDb: req.audioGainDb,
    );
    // 物化的整段音频临时文件用完即删（裁好的 immersion_audio.* 才是产物）。
    if (materialized != null) {
      try {
        File(materialized).deleteSync();
      } catch (_) {}
    }
    return audioPath;
  }

  /// 互联 host 端裁回来的片段（[clipPath]，本机文件）落成本次卡片要的句子音频：
  ///
  /// - 补上跟随播放音量的增益（[ImmersionMiningRequest.audioGainDb]）：host 的
  ///   `clipaudio` 端点只裁不调增益，新老 host 都一样；
  /// - 转成本次媒体档的句子音频格式（[MiningMediaCompression.audioFormat]）：`clipaudio`
  ///   的 wire 格式固定是 ADTS `.aac`（协议契约，新老 host 都一样），而用户可能选了 MP3
  ///   （拍板 KVaud-OVEf），iOS 默认也要 `.m4a`（AnkiMobile 不收裸 `.aac`，BUG-644）。
  ///
  /// 两件事都在本机对这几十 KB 的成品再走一遍同一个抽取器，而不是另开一条只有新 host
  /// 才认的协议参数。都不需要时原样返回 [clipPath]（现状）。
  ///
  /// 失败不丢卡：片段本身是好的，只是没跟上音量 / 格式——记诊断日志后用原片段落卡。
  Future<String> _finalizeLocalClip(
    ImmersionMiningRequest req, {
    required String clipPath,
    required MiningMediaCompression compression,
    required String tempDir,
  }) async {
    final String targetExtension = compression.audioFormat.extension;
    final bool needsGain = buildFfmpegVolumeFilter(req.audioGainDb) != null;
    final bool needsFormat =
        p.extension(clipPath).toLowerCase() != '.$targetExtension';
    if (!needsGain && !needsFormat) return clipPath;
    String? failure;
    final String? finalized = await _audio(
      inputPath: clipPath,
      startMs: 0,
      endMs: req.clipEndMs - req.clipStartMs,
      outputPath: '$tempDir/immersion_audio_final.$targetExtension',
      audioChannels: compression.audioChannels,
      audioBitrate: compression.audioBitrate,
      onFailure: (String summary) => failure ??= summary,
      gainDb: needsGain ? req.audioGainDb : null,
    );
    if (finalized == null) {
      engineLog.logDiagnostic(
        'Anki.remoteAudioClipFinalize',
        'gain ${req.audioGainDb} dB / format .$targetExtension not applied: '
            '${failure ?? 'unknown'}',
      );
      return clipPath;
    }
    try {
      File(clipPath).deleteSync();
    } catch (_) {}
    return finalized;
  }

  /// 中置声道 FC 的句子音频；取不到返回 null 并经 [onAudioSourceFallback] 说明原因。
  ///
  /// - 不走互联 host 端裁（host 的 clipaudio 端点不认中置声道），直接 ffmpeg 对源裁；
  ///   远端流照常带 TLS 钉扎与请求头。
  /// - 调用方不知道声道布局时（[ImmersionMiningRequest.audioFrontCenterNeedsProbe]）
  ///   先 ffprobe 确认有 FC：`pan` 对没有 FC 的布局不报错、只会产出一段静音。
  /// - 中置抽取的失败摘要只进诊断日志，不进 [reportAudio]：随后整条音轨的回退若也
  ///   失败，中止原因应是那次失败，而不是这里。
  Future<String?> _resolveFrontCenterAudio(
    ImmersionMiningRequest req, {
    required MiningMediaCompression compression,
    required String tempDir,
    required String audioSrc,
    AudioSourceFallbackReporter? onAudioSourceFallback,
  }) async {
    final int streamIndex = req.audioStreamIndex ?? 0;
    if (req.audioFrontCenterNeedsProbe) {
      final ({String? layout, int? channels}) probed =
          await _probeChannelLayout(
            inputPath: audioSrc,
            audioStreamIndex: streamIndex,
            tlsPinSha256: req.mediaSourceTlsPinSha256,
            httpHeaders: req.mediaSourceHttpHeaders,
          );
      final bool? hasCenter = channelLayoutHasFrontCenter(
        probed.layout,
        channelCount: probed.channels,
      );
      if (hasCenter != true) {
        onAudioSourceFallback?.call(
          hasCenter == false
              ? SentenceAudioFallbackReason.noFrontCenter
              : SentenceAudioFallbackReason.frontCenterUnknown,
        );
        return null;
      }
    }
    final int audioOffsetMs = req.audioSource == null
        ? req.mediaTimeOffsetMs
        : 0;
    final String? path = await _frontCenterAudio(
      inputPath: audioSrc,
      startMs: req.clipStartMs - audioOffsetMs,
      endMs: req.clipEndMs - audioOffsetMs,
      outputPath:
          '$tempDir/immersion_audio.${compression.audioFormat.extension}',
      audioStreamIndex: req.audioStreamIndex,
      audioStreamCount: req.audioStreamCount,
      audioChannels: 1,
      audioBitrate: compression.audioBitrate,
      onFailure: (String summary) =>
          engineLog.logDiagnostic('Anki.frontCenterAudio', summary),
      tlsPinSha256: req.mediaSourceTlsPinSha256,
      httpHeaders: req.mediaSourceHttpHeaders,
      gainDb: req.audioGainDb,
    );
    if (path == null) {
      onAudioSourceFallback?.call(
        SentenceAudioFallbackReason.frontCenterFailed,
      );
    }
    return path;
  }

  /// 给已落盘的静态封面 [path] 打码，返回打好码的新文件路径；解不开 / 读写失败返回
  /// null（调用方据此不要封面）。扩展名跟随实际编码（PNG 源 → PNG，其余 → JPEG）。
  Future<String?> _applyCoverMosaic(
    String path,
    List<MiningMosaicRegion> regions, {
    required String tempDir,
    required int jpegQuality,
    required void Function(String summary) reportCover,
  }) async {
    try {
      final Uint8List source = await File(path).readAsBytes();
      final MosaicEncodedImage? out = await mosaicEncodedImageAsync(
        source,
        regions,
        jpegQuality: jpegQuality,
      );
      if (out == null) {
        reportCover('cover mosaic failed: image not decodable');
        return null;
      }
      return await _writeBytes(
        tempDir,
        'immersion_mosaic.${out.extension}',
        out.bytes,
      );
    } on Exception catch (e) {
      reportCover('cover mosaic failed: $e');
      return null;
    }
  }

  Future<String> _writeBytes(String dir, String name, Uint8List bytes) async {
    final File f = File('$dir/$name');
    await f.writeAsBytes(bytes, flush: true);
    return f.path;
  }
}
