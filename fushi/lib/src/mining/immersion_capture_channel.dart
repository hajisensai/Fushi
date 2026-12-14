import 'dart:io';
import 'package:flutter/services.dart';
import 'package:fushi/src/mining/immersion_mining_engine.dart'
    show
        AnimatedClipExtraction,
        AudioExtractor,
        GifExtractor,
        StillFrameExtraction,
        extractAnimatedClipWithFallback,
        extractStillWithFallback;
import 'package:fushi_engine/mining/sentence_audio_format.dart'
    show SentenceAudioFormat;
import 'package:fushi_engine/mining/immersion_mining_request.dart';
import 'package:fushi_engine/media/video/video_clip_exporter.dart';
import 'package:fushi_engine/utils/misc/synchronized_video_exporter.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart';
import 'package:fushi_anki/fushi_anki.dart'
    show AnkiMiningSource, MiningMosaicRegion;
import 'package:fushi_platform/fushi_channels.dart';

/// 第二层B（TODO-1000）：驱动后台专用软解 WebView2 实例抓 Netflix 片段音画。仅 Windows。
/// native 缺失（未构建 / 非 Windows）时 [capture] 返回 error，seam 降级为 2A 截图卡。
abstract final class ImmersionCaptureChannel {
  static const MethodChannel _channel = FushiChannels.immersionCapture;

  static Future<ImmersionCaptureResult> capture({
    required String netflixVideoId,
    required int clipStartMs,
    required int clipEndMs,
    int fps = 8,
    int width = 320,
  }) async {
    try {
      final Map<Object?, Object?>? r = await _channel
          .invokeMethod<Map<Object?, Object?>>('capture', <String, Object?>{
            'videoId': netflixVideoId,
            'startMs': clipStartMs,
            'endMs': clipEndMs,
            'fps': fps,
            'width': width,
          });
      return ImmersionCaptureResult.fromMap(r ?? const <Object?, Object?>{});
    } on PlatformException catch (e) {
      return ImmersionCaptureResult(error: e.message ?? 'capture failed');
    } on MissingPluginException {
      return const ImmersionCaptureResult(
        error: 'immersion_capture unavailable',
      );
    }
  }
}

/// BUG-1416：静态帧模式下「取片段里的哪一刻」。[offsetMs] 是**片段内偏移**（毫秒，t=0 起）。
///
/// [exact] = 这个偏移是由真实时间信息换算出来的（制卡时刻 / 句首的视频时间 − 片段时间基锚点）。
/// false = 换算所需的时间信息没随请求传下来（老版扩展），只能退到片段起点 —— 仍是静态帧（用户
/// 选的就是静态帧），但**不是**制卡那一刻的帧。调用方据此写诊断日志，不静默糊弄过去。
typedef ClipStillTarget = ({int offsetMs, bool exact});

/// 抽单帧的注入点（默认 [extractVideoFrameViaFfmpeg] 真身，测试注入假件）。逐参对齐真身。
///
/// 与 `immersion_mining_engine.dart` 的 `FrameExtractor` 分开声明，因为这条路必须显式下发
/// [decodeFromStart]：录制片段是无 Cues 索引的 MediaRecorder webm，输入定位取不准帧。
typedef ClipFrameExtractor =
    Future<String?> Function({
      required String inputPath,
      required String outputPath,
      double atSeconds,
      bool decodeFromStart,
      FfmpegFailureReporter? onFailure,
      String? tlsPinSha256,
      // BUG-2366：同 `FrameExtractor.diagnosticOnly`——非末次编码尝试的失败是能力探测，
      // 不是错误。两条静图链共用 [extractStillWithFallback] 下发本参数。
      bool diagnosticOnly,
    });

/// 纯函数：把用户的图片模式偏好 + 请求里的三个**视频时间**换算成片段内偏移。可单测。
///
/// 返回 null = 不取静态帧（用户选动图）→ 调用方走既有动图链，行为逐字不变。
///
/// 三个时间同处「视频时间」基（`video.currentTime`），故减法直接成立；[clipAnchorMs] 是片段
/// t=0 对应的视频时间，由扩展实测下发（见 [ImmersionMinePayload.clipAnchorMs] —— 绝不能假设
/// 它等于句首，seek 落定/缓冲/起播推进量都在里面）。
///
/// 结果夹到 `[0, durationMs]`：durationMs 是墙钟时长，本就是真实时长的**上界**，夹取只挡住
/// 明显越界的脏输入，不引入偏移。
ClipStillTarget? resolveClipStillTarget({
  required VideoMiningImageMode imageMode,
  required int? clipAnchorMs,
  required int? cueStartMs,
  required int? mineAtMs,
  required int durationMs,
}) {
  if (!imageMode.isStill) return null;
  final int? targetVideoMs = switch (imageMode) {
    // 用户拍板：「按制卡时候的时间来」——制卡那一刻的视频时间，不是句首、更不是片段首帧。
    VideoMiningImageMode.currentFrame => mineAtMs,
    VideoMiningImageMode.subtitleStart => cueStartMs,
    VideoMiningImageMode.gif || VideoMiningImageMode.videoClip => null,
  };
  if (clipAnchorMs == null || targetVideoMs == null) {
    return (offsetMs: 0, exact: false);
  }
  final int raw = targetVideoMs - clipAnchorMs;
  final int upper = durationMs > 0 ? durationMs : 0;
  return (offsetMs: raw.clamp(0, upper), exact: true);
}

class ImmersionCaptureResult {
  const ImmersionCaptureResult({
    this.gifBytes,
    this.audioBytes,
    this.error,
    this.animatedFormat = MiningAnimatedFormat.gif,
    this.coverIsStill = false,
    this.coverIsVideo = false,
    this.stillFormat = MiningStillFormat.jpg,
    this.clipFormat = MiningClipFormat.mp4H264,
    this.audioFormat = SentenceAudioFormat.aac,
  });

  /// 动图封面字节。字段名与 MethodChannel 的 wire key `gifBytes` 一样是历史名，**不代表
  /// 内容一定是 GIF**——实际格式看 [animatedFormat]。wire key 是 native 契约，冻结不改。
  final Uint8List? gifBytes;
  final Uint8List? audioBytes;
  final String? error;

  /// [gifBytes] **实际被编码成的**格式（不是用户选的那个）。
  ///
  /// 必须随字节一起带出来：[transcodeClipToCapture] 在首选格式的编码器缺失时会降级 GIF，
  /// 调用方若按用户偏好拼文件名，就会写出 `netflix_clip.avif` 里装 GIF 字节的卡（Anki 按
  /// 扩展名判 MIME → 封面显示不出来）。与 galgame 侧 `GalWindowAnimatedCapture` 同形。
  ///
  /// 默认 [MiningAnimatedFormat.gif]：截图降级（无动图）与 native 后台实例路径都只可能
  /// 是 GIF，此时该字段不参与文件名（见 [buildImmersionRequest] 的 `coverIsAnimated`）。
  final MiningAnimatedFormat animatedFormat;

  /// BUG-1416：[gifBytes] 里装的是**单帧 JPEG**（用户选了静态帧），不是动图。
  ///
  /// 为什么不新开一个 `stillBytes` 字段：[gifBytes] 就是这条链路的「封面字节」通道，
  /// 分成两个字段会让每个下游都长出一对 if。字节走原通道，用这个布尔说明它是什么——
  /// 与 [animatedFormat] 同样是「实际产出物的自描述」。
  /// [animatedFormat] 在本值为 true 时不参与文件名（改由 [stillFormat] 参与）。
  final bool coverIsStill;

  /// 封面字节通道里装的是**一个音画同步片段**（含句子声音），格式见 [clipFormat]。
  final bool coverIsVideo;

  /// [coverIsVideo] 为 true 时片段**实际被编码成的**格式（首选编不出来会降级，
  /// 见 [MiningClipFormat.encodeAttempts]）。与 [animatedFormat] 同一理由：文件名必须
  /// 跟随真实字节——`.webm` 内嵌播放、`.mp4` 走原生播放器，拼错扩展名渲染方式就错。
  final MiningClipFormat clipFormat;

  /// [coverIsStill] 为 true 时，[gifBytes] 里那张静态帧**实际被编码成的**格式。
  ///
  /// 与 [animatedFormat] 同一理由：`transcodeClipToCapture` 在 png 编码器缺失时会退回
  /// JPEG，调用方按用户偏好拼名就会写出 `.png` 里装 JPEG 的卡。默认
  /// [MiningStillFormat.jpg] —— 动图路径与 native 后台实例路径都不产静态帧，此时该字段
  /// 不参与文件名（见 [buildImmersionRequest] 的 `coverIsAnimated`）。
  final MiningStillFormat stillFormat;

  /// [audioBytes] **实际被编码成的**句子音频格式（与 [animatedFormat] 同理：文件名按它拼，
  /// 不按用户所选猜）。[transcodeClipToCapture] 按本次媒体档的格式编；native 后台实例的
  /// wire 契约里没有格式字段，恒取默认 AAC。
  final SentenceAudioFormat audioFormat;

  bool get ok => error == null;

  /// native 后台软解实例（[ImmersionCaptureChannel.capture]）的 wire 契约里只有 GIF 字节，
  /// 没有格式字段 —— 那条链路的编码在 native 侧写死 GIF。故这里恒取默认 gif，不去猜。
  /// 将来 native 支持多格式时，在 wire 上补 `format` 键并在此解析。
  static ImmersionCaptureResult fromMap(Map<Object?, Object?> m) =>
      ImmersionCaptureResult(
        gifBytes: m['gifBytes'] as Uint8List?,
        audioBytes: m['audioBytes'] as Uint8List?,
        error: m['error'] as String?,
      );
}

/// 纯函数：给定 payload + 后台抓取结果 → 引擎请求。可单测降级逻辑。
///
/// [cap] `ok` 时优先用后台抓的 GIF/音频（GIF 缺则回落截图）；失败时降级为 2A 截图卡
/// （无音频，requireAudio=false 不中止）。任何情况下 mediaSource=null（Netflix 无本地源）。
///
/// TODO-1303：[audioExpected] 由调用方按来源判定「这条来源本应带音频」——录制片段
/// （[ImmersionMinePayload.clipBytes] 非空，Netflix 播放必有音轨）恒为 true。为 true 时
/// [requireAudio]=true → 引擎在最终无音频（转码/抓取丢音轨）时中止，不再静默降级成无声
/// 卡还报成功（「只本应有音频却失败才算失败」）。为 false（2A 截图卡 / 后台软解不可用）时
/// [requireAudio]=false → 截图卡本就无音频，不算失败。旧实现按 `audio != null` 推 requireAudio
/// 是自毁的——音频恰好丢时反而关掉了守卫。
/// 这份 payload 是不是 **Netflix 那条捕获路**来的。
///
/// 判据取 Netflix 独有的两个字段：扩展录制的片段字节、或后台软解用的 `netflixVideoId`；
/// 两者皆无即非 Netflix 来源。**故意收成一个原语**：这个判断此前在
/// [buildImmersionRequest] 里就地写了一份，而 `app_model` 的兜底失败分支又硬编码了字面
/// 「Netflix 制卡失败」——于是 primevideo / hulu.jp / tver.jp / bilibili.tv（manifest 已
/// 纳入范围、`fushiClipSource()` 返回 null → 走同一条兜底路）失败时，用户看到的是
/// 「**Netflix** 制卡失败」。多一个入口就会多一次漂移，所以只留这一个判据。
bool immersionPayloadFromNetflix(ImmersionMinePayload p) =>
    p.clipBytes != null || p.netflixVideoId != null;

ImmersionMiningRequest buildImmersionRequest(
  ImmersionMinePayload p,
  ImmersionCaptureResult cap, {
  required bool audioExpected,
  VideoMiningImageMode imageMode = VideoMiningImageMode.gif,
  bool omitAudio = false,
  bool omitCover = false,
  List<MiningMosaicRegion> coverMosaic = const <MiningMosaicRegion>[],
}) {
  final bool useCapture = cap.ok;
  // 同步片段只在捕获**真的**给出了音画片段时成立。片段模式是默认值：没录到片段的来源
  // （后台软解动图、2A 截图）照常用手上的封面出卡，不声称同步，也不丢封面。
  final bool synchronizedVideo =
      imageMode == VideoMiningImageMode.videoClip &&
      useCapture &&
      cap.coverIsVideo &&
      cap.gifBytes != null;
  final Uint8List? cover = useCapture
      ? (cap.gifBytes ?? p.screenshotBytes)
      : p.screenshotBytes;
  final bool coverFromCapture = useCapture && cap.gifBytes != null;
  final bool coverIsAnimated = coverFromCapture && !cap.coverIsStill;
  // 媒体临时文件名的前缀 = **这份字节哪来的**（[ImmersionMiningEngine] 文件头把
  // `netflix_frame` / `external_window` / `netflix_shot` 明确定义成来源标记）。
  // 本函数过去只服务 Netflix 一条路，于是前缀被写死成 `netflix_`；扩展现在会在任意网页
  // （bilibili.com 等）取当前解码帧走同一条 provided 字节路，再叫 netflix_* 就是让媒体库里
  // 一张 B 站的卡标着 netflix——与该命名的用途正相反。判据取 Netflix 那条路**独有**的两个
  // 字段：录制片段字节、或后台软解用的 netflixVideoId；两者皆无即非 Netflix 来源。
  final bool fromNetflix = immersionPayloadFromNetflix(p);
  final String origin = fromNetflix ? 'netflix' : 'web';
  // BUG-1416：三种封面各自的名字（Anki 按扩展名判 MIME），分开命名——媒体库里一眼看得出
  // 这张卡的封面是哪条路产出的。片段里抽的静态帧跟随 [ImmersionCaptureResult.stillFormat]
  // （用户偏好，降级后为实际格式）；2A 截图是扩展直接给的字节、不经我们编码，恒 JPEG。
  final String coverName = synchronizedVideo
      ? '${origin}_clip.${cap.clipFormat.fileExtension}'
      : coverIsAnimated
      ? '${origin}_clip.${cap.animatedFormat.fileExtension}'
      : coverFromCapture
      ? '${origin}_frame.${cap.stillFormat.fileExtension}'
      : '${origin}_shot.jpg';
  final Uint8List? audio = useCapture ? cap.audioBytes : null;
  return ImmersionMiningRequest(
    fields: p.fields,
    mediaSource: null,
    // BUG-2127：卡面时间窗原样透传（扩展上报的播放器时间轴）。这里曾硬编码 0，因为
    // 当时 `hasRange` 就是「窗非空」，填真值会连带打开区间抽取——而 Netflix 前台
    // `mediaSource == null`，根本没有可裁的源。判据收敛到
    // [ImmersionMiningRequest.hasRange]（窗非空 **且** 有源）之后两者解耦：窗只喂卡面
    // `{clip-timestamp}`，抽取路径照旧关着。
    clipStartMs: p.clipStartMs ?? 0,
    clipEndMs: p.clipEndMs ?? 0,
    sentence: p.sentence,
    cueSentence: p.cueSentence,
    subtitleTracks: p.subtitleTracks,
    // BUG-676：扩展不发 documentTitle 时的回落。同样不能恒为 'Netflix'——非 Netflix 来源
    // 的卡上写着 Netflix 是错的事实，不是缺省值。扩展现在会带页面标题上来，这条回落只在
    // 老版扩展/标题为空时触发。
    documentTitle: p.documentTitle ?? (fromNetflix ? 'Netflix' : 'Web'),
    sourceUrl: p.sourceUrl,
    source: AnkiMiningSource.video,
    imageMode: imageMode,
    providedCoverBytes: cover,
    // 扩展名跟随**实际产出格式**，不是用户所选：编码器缺失时捕获内部已降级 GIF，按所选
    // 格式拼名会写出 `.avif` 里装 GIF 字节的卡（Anki 按扩展名判 MIME → 封面不显示）。
    providedCoverName: coverName,
    providedAudioBytes: audio,
    providedAudioName: audio == null
        ? null
        : '${origin}_audio.${cap.audioFormat.extension}',
    requireAudio: synchronizedVideo || audioExpected,
    // 本次覆盖项（「高级制卡」/ 制卡按钮方案）：不要音频 / 不要图片 / 打码。
    omitAudio: omitAudio,
    omitCover: omitCover,
    coverMosaic: coverMosaic,
  );
}

/// TODO-1000：把浏览器扩展在播放中录到的字幕片段（webm/mp4 字节）用 ffmpeg 转 GIF + 抽音频，
/// 组成 [ImmersionCaptureResult]（Netflix 唯一「不回放」的 GIF 来源）。复用已验证的
/// [extractClipGifViaFfmpeg] / [extractAudioSegmentViaFfmpeg]。
/// 转码失败（黑帧/无音轨/ffmpeg 不可用）返回 error，seam 降级为截图卡。
///
/// 录到的片段本身即整句：扩展 Netflix 批量录制 seek 到句首 → 播到字幕变化(=句末)停录，片段边界
/// 即句子边界；且全自动回放（无查词交互、光标/字幕已隐藏），帧里本就无鼠标/弹窗。故整段转码
/// [0, durationMs]，不做段内窗裁剪。
/// V16#4：之前本函数的段内时间窗 + GIF 收口偏移参数是无来源死代码（扩展 mineClip 从不发这些偏
/// 移，Netflix clip 一直回落整段），已删。若将来加入「实时查词捕获」模型（非批量、播放中查词冻结
/// 帧），届时再重新引入段内句子窗 + GIF 收口到查词交互前的偏移；批量录制路径不适用。
///
/// [format] 是用户的动图格式偏好（`video_mining_animated_format`）。这条链路过去把输出
/// 硬写成 `clip.gif` 且不传 format，导致扩展制卡恒出 GIF、完全不吃偏好；现在与 app 内
/// 视频、YouTube 共用 [extractAnimatedClipWithFallback]，格式与编码参数成对下发，编码器
/// 缺失（统一 FFmpeg 五端都带 libsvtav1/libwebp，只有用户自带的外部 ffmpeg 可能缺）时自动降级 GIF 并**同时换回 GIF 的封顶
/// 参数**，产出格式经 [ImmersionCaptureResult.animatedFormat] 带回给文件名。
///
/// BUG-1416：[stillTarget] 非 null（用户选了静态帧）时**不编动图**，改在片段内
/// [ClipStillTarget.offsetMs] 处抽一帧 JPEG 当封面（音频照抽，两种模式一致）。用户拍板
/// 「肯定是按制卡时候的时间来」——所以取的不是片段首帧，而是制卡那一刻在片段里的位置。
/// 偏移换算见 [resolveClipStillTarget]；取帧走 `decodeFromStart`（录制片段无 Cues 索引，
/// 输入定位会落到最近关键帧）。
///
/// [gifExtractor] / [audioExtractor] / [frameExtractor] 供测试注入，默认指向 ffmpeg 真身。
typedef CaptureVideoExporter =
    Future<VideoClipExportResult> Function({
      required String videoPath,
      required int startMs,
      required int endMs,
      required String outputPath,
      bool decodeFromStart,
      String? cropFilter,
      MiningClipFormat format,
    });

Future<ImmersionCaptureResult> transcodeClipToCapture(
  Uint8List clipBytes, {
  required int durationMs,
  required MiningMediaCompression compression,
  required String tempDir,
  VideoMiningImageMode imageMode = VideoMiningImageMode.gif,
  MiningAnimatedFormat format = MiningAnimatedFormat.gif,
  MiningStillFormat stillFormat = MiningStillFormat.jpg,
  MiningClipFormat clipFormat = MiningClipFormat.mp4H264,
  ClipStillTarget? stillTarget,
  ClipCropFraction? crop,
  GifExtractor gifExtractor = extractClipGifViaFfmpeg,
  AudioExtractor audioExtractor = extractAudioSegmentViaFfmpeg,
  ClipFrameExtractor frameExtractor = extractVideoFrameViaFfmpeg,
  CaptureVideoExporter videoExporter = exportSynchronizedVideoClip,
}) async {
  // BUG-2192：网飞录屏片段四周是播放器黑底——按扩展给的可见画面比例矩形先 crop 再
  // 抽动图/静帧。只对默认的 ffmpeg 真身包一层（注入的测试假件签名不带 crop，原样不动），
  // 不改两个 typedef——那会波及九个测试文件里的假件签名。
  final String? cropFilter = crop?.ffmpegFilter;
  final GifExtractor gifs =
      cropFilter == null || gifExtractor != extractClipGifViaFfmpeg
      ? gifExtractor
      : ({
          required String inputPath,
          required int startMs,
          required int endMs,
          required String outputPath,
          int fps = 8,
          int width = 320,
          MiningAnimatedFormat format = MiningAnimatedFormat.gif,
          bool diagnosticOnly = false,
          FfmpegFailureReporter? onFailure,
          String? tlsPinSha256,
          Map<String, String> httpHeaders = const {},
        }) => extractClipGifViaFfmpeg(
          inputPath: inputPath,
          startMs: startMs,
          endMs: endMs,
          outputPath: outputPath,
          fps: fps,
          width: width,
          format: format,
          diagnosticOnly: diagnosticOnly,
          onFailure: onFailure,
          tlsPinSha256: tlsPinSha256,
          httpHeaders: httpHeaders,
          cropFilter: cropFilter,
        );
  final ClipFrameExtractor frames =
      cropFilter == null || frameExtractor != extractVideoFrameViaFfmpeg
      ? frameExtractor
      : ({
          required String inputPath,
          required String outputPath,
          double atSeconds = 10.0,
          bool decodeFromStart = false,
          FfmpegFailureReporter? onFailure,
          String? tlsPinSha256,
          bool diagnosticOnly = false,
        }) => extractVideoFrameViaFfmpeg(
          inputPath: inputPath,
          outputPath: outputPath,
          atSeconds: atSeconds,
          decodeFromStart: decodeFromStart,
          onFailure: onFailure,
          tlsPinSha256: tlsPinSha256,
          cropFilter: cropFilter,
          diagnosticOnly: diagnosticOnly,
        );
  final Directory dir = Directory('$tempDir/nf_clip_${clipBytes.length}');
  await dir.create(recursive: true);
  try {
    final File clip = File('${dir.path}/clip.webm');
    await clip.writeAsBytes(clipBytes, flush: true);
    final int endMs = durationMs > 0 ? durationMs : 6000;
    if (imageMode == VideoMiningImageMode.videoClip) {
      // 首选格式编不出来按 encodeAttempts 降级；实际格式经 clipFormat 带回给文件名。
      final ClipFormatExport exported = await exportWithClipFormatFallback(
        format: clipFormat,
        outputStem: '${dir.path}/clip_out',
        attempt: (MiningClipFormat format, String outputPath) => videoExporter(
          videoPath: clip.path,
          startMs: 0,
          endMs: endMs,
          outputPath: outputPath,
          decodeFromStart: true,
          cropFilter: cropFilter,
          format: format,
        ),
      );
      final VideoClipExportResult video = exported.result;
      if (!video.isSuccess) {
        return ImmersionCaptureResult(
          error:
              'synchronized video transcode failed: '
              '${video.detail ?? video.failure?.name}',
        );
      }
      return ImmersionCaptureResult(
        gifBytes: await File(video.outputPath!).readAsBytes(),
        coverIsVideo: true,
        clipFormat: exported.format,
      );
    }
    // 静态帧模式：片段内定点抽一帧，**不进** extractAnimatedClipWithFallback（既是行为正确
    // 性，也避免顶格档动图编码那种大体积开销 —— 静态帧不吃 gifFps/gifWidth）。
    // 输出扩展名由 [MiningStillFormat.fileExtension] 给（ffmpeg 按扩展名选编码器），降级
    // 走与引擎链**同一份** [extractStillWithFallback]（BUG-2366：这里以前自己写了一遍
    // 循环，漏掉了「非末次尝试的失败是能力探测、不记用户可见错误」）；实际用成的那个
    // 格式随结果带回，供文件名跟随真实字节。
    String? framePath;
    MiningStillFormat producedStillFormat = MiningStillFormat.jpg;
    if (stillTarget != null) {
      final StillFrameExtraction? still = await extractStillWithFallback(
        format: stillFormat,
        attempt:
            (
              MiningStillFormat attempt, {
              required bool diagnosticOnly,
              required FfmpegFailureReporter? onFailure,
            }) => frames(
              inputPath: clip.path,
              outputPath: '${dir.path}/clip_frame.${attempt.fileExtension}',
              atSeconds: stillTarget.offsetMs / 1000.0,
              decodeFromStart: true,
              diagnosticOnly: diagnosticOnly,
              onFailure: onFailure,
            ),
      );
      framePath = still?.path;
      if (still != null) producedStillFormat = still.format;
    }
    // 输出扩展名由每次尝试的格式补（ffmpeg 按扩展名选 muxer），故这里只给不含扩展名的前缀。
    final AnimatedClipExtraction? animated = stillTarget != null
        ? null
        : await extractAnimatedClipWithFallback(
            format: format,
            inputPath: clip.path,
            startMs: 0,
            endMs: endMs,
            outputPathStem: '${dir.path}/clip',
            compression: compression,
            extractor: gifs,
          );
    final String? audioPath = await audioExtractor(
      inputPath: clip.path,
      startMs: 0,
      endMs: endMs,
      outputPath: '${dir.path}/clip.${compression.audioFormat.extension}',
      audioChannels: compression.audioChannels,
      audioBitrate: compression.audioBitrate,
    );
    // 封面字节走同一个通道（[ImmersionCaptureResult.gifBytes]），是不是静态帧由
    // coverIsStill 说明——不为静态帧另开一条并行字段/分支。
    final String? coverPath = framePath ?? animated?.path;
    final Uint8List? cover = coverPath != null
        ? await File(coverPath).readAsBytes()
        : null;
    final Uint8List? audio = audioPath != null
        ? await File(audioPath).readAsBytes()
        : null;
    if (cover == null && audio == null) {
      return const ImmersionCaptureResult(
        error: 'clip transcode produced nothing',
      );
    }
    return ImmersionCaptureResult(
      gifBytes: cover,
      audioBytes: audio,
      // 实际产出格式（可能已降级），不是用户所选。cover==null / 静态帧时不参与文件名。
      animatedFormat: animated?.format ?? MiningAnimatedFormat.gif,
      audioFormat: compression.audioFormat,
      coverIsStill: framePath != null,
      // 同上：实际编成的静图格式（可能已从 png 退回 jpg），不是用户所选。
      stillFormat: producedStillFormat,
    );
  } catch (e) {
    return ImmersionCaptureResult(error: 'clip transcode failed: $e');
  } finally {
    if (dir.existsSync()) {
      await dir.delete(recursive: true);
    }
  }
}
