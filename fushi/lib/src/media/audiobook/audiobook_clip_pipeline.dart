/// 有声书「导出片段视频」的合成管线，与界面无关：cue 计划 → 裁音频 → 离屏渲画面 →
/// 合成 H.264 .mp4。阅读器选区导出（`reader_fushi/audiobook.part.dart`）与操作
/// `audiobook.clip`（`ops/ctl_audiobook_export_routes.dart`）共用这一份，画面与声音不会分叉；
/// 交付（另存 / 分享 / 写到指定路径）归调用方。
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart'
    show extractAudioSegmentViaFfmpeg;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/audiobook_clip_export.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_layout.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_webview_render.dart';
import 'package:fushi/src/media/audiobook/lyrics_cue_text.dart';
import 'package:fushi/src/media/audiobook/mining_audio_clip.dart';
import 'package:fushi/src/media/audiobook/remote/audiobook_remote_playback.dart'
    show AudiobookTrackInput;
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show ReaderThemeColors;
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// TODO-1115：有声书片段视频「多句连读 + 逐句高亮跟随」动态导出计划（纯数据）。
///
/// [globalStartMs]/[globalEndMs] 是整段完整音频窗口（首句 head-padded start .. 末句
/// tail-padded end，含 A/V 偏移），音频裁剪与帧计划共用。[cueSpans] 是有序（升序）
/// 单文件多句，供逐句高亮渲帧。单句选区时 [cueSpans] 只有一元素，动态路径仍可跑（等价
/// 单句动态），失败时管线回退单句静态。
class AudiobookClipPlan {
  const AudiobookClipPlan({
    required this.audioFileIndex,
    required this.globalStartMs,
    required this.globalEndMs,
    required this.cueSpans,
    this.selectionEmphasis = const <AudiobookClipEmphasisRange?>[],
    this.imagesByCueIndex = const <List<Uint8List>>[],
  });

  final int audioFileIndex;
  final int globalStartMs;
  final int globalEndMs;
  final List<AudiobookClipCueSpan> cueSpans;

  /// 拍板 GQoBc2cIjq：与 [cueSpans] 同下标对齐的「用户选区在该句里的强调范围」
  /// （null = 该句不强调）。卡片恒显示整段 cue 文本（与裁出的音频一致）；cue 文本与
  /// 选区完全一致或选区定位不到时全为 null。取代 BUG-968/BUG-1321 的「文本一致」
  /// 降级开关——不一致不再把画面降成只有选区的静态卡。
  final List<AudiobookClipEmphasisRange?> selectionEmphasis;

  /// TODO-1127：与 [cueSpans] 同下标对齐的「每句后夹带插图」列表（选区里夹在该句之后的
  /// EPUB 插图字节，已降采样）。绝大多数句子为空列表；空则等价旧行为（只渲文本）。
  final List<List<Uint8List>> imagesByCueIndex;

  /// 画面句段（与 [cueSpans] 同下标）：动态逐句高亮与它失败后的静态卡共用。
  List<AudiobookClipTextSegment> get segments => <AudiobookClipTextSegment>[
    for (int i = 0; i < cueSpans.length; i++)
      AudiobookClipTextSegment(
        text: cueSpans[i].text,
        rubies: cueSpans[i].rubies,
        // TODO-1127：该句后夹带的插图，渲在该句文本之后。
        images: i < imagesByCueIndex.length
            ? imagesByCueIndex[i]
            : const <Uint8List>[],
        emphasis: i < selectionEmphasis.length ? selectionEmphasis[i] : null,
      ),
  ];
}

/// 把一组有序、同一音频文件的 cue [span] 做成导出计划。
///
/// `plan` 为 null = 分类不可导出；此时 `range` 仍可能非空（超时长上限），调用方据此给出
/// 诚实的「太长」（BUG-1320），不能当成「没窗口」。
///
/// 单一真相源：窗口用 [clipExportGlobalRange]（首句 head-padded .. 末句尾 padding 放宽到
/// [kClipExportTailPadMs]，中间句连续不被 tailCap 切），音频裁剪与帧计划共用。
///
/// [bookTexts] = 各 cue 对应的 EPUB 正文（带振假名），null 时退回 cue 文本；[selectedText]
/// 是用户选区（没有选区时给整段文本）；[images] 是选区里夹带的插图。
({AudiobookClipPlan? plan, AudioPlaybackRange? range}) buildAudiobookClipPlan({
  required List<AudioCue> span,
  required List<AudioCue> allCues,
  required int delayMs,
  required int audioFileCount,
  required String selectedText,
  required List<LyricsCueText>? bookTexts,
  List<({int normOffset, Uint8List bytes})> images =
      const <({int normOffset, Uint8List bytes})>[],
}) {
  final AudioPlaybackRange? globalRange = clipExportGlobalRange(
    span: span,
    allCues: allCues,
    delayMs: delayMs,
  );
  // TODO-1147：globalRange 已按 A/V 偏移平移 +delayMs，cue 起止必须同步平移，否则逐句
  // 高亮整体偏移 delayMs。
  final List<AudiobookClipCueSpan> cueSpans = withAudiobookClipBookText(
    clipCueSpansWithDelay(span: span, delayMs: delayMs),
    bookTexts,
  );
  final AudiobookClipMultiCueResult result = classifyAudiobookClipMultiCue(
    selectedText: selectedText,
    audioFileCount: audioFileCount,
    globalRange: globalRange,
    cueSpans: cueSpans,
  );
  // BUG-1320：分类不可导出时**不能**一律当作没窗口——那会把「窗口超上限」和「压根没
  // 窗口」压成同一个信号。[audiobookClipPlanRange] 只在真的没窗口时才返回 null。
  final AudioPlaybackRange? planRange = audiobookClipPlanRange(
    kind: result.kind,
    globalRange: globalRange,
  );
  if (!result.isExportable) return (plan: null, range: planRange);

  // 对齐 cue 是字幕数据，措辞可能与选区不同，cue 也可能宽于选区。BUG-1321：此时**绝不丢
  // 计划**。拍板 GQoBc2cIjq：画面显示整段 cue 文本 + 逐句高亮（与音频一致），选区能定位
  // 到时加强调，定位不到就不画强调。
  final List<AudiobookClipEmphasisRange?> selectionEmphasis =
      audiobookClipSelectionEmphasis(
        selectedText: selectedText,
        cueTexts: <String>[
          for (final AudiobookClipCueSpan cueSpan in result.cueSpans)
            cueSpan.text,
        ],
      );
  // TODO-1127：插图按归一化文档位置分配到各 cue 段之后；解不出位置的 cue 传 null，不作
  // 归属锚点。`span` 与 result.cueSpans 同序等长，下标对齐。
  final List<List<Uint8List>> imagesByCueIndex = assignClipImagesToCues(
    cueNormStarts: <int?>[
      for (final AudioCue c in span)
        switch (SubtitleRematchCodec.tryDecode(c.textFragmentId)) {
          final SubtitleRematchFragment f when f.normCharStart >= 0 =>
            f.normCharStart,
          _ => null,
        },
    ],
    images: images,
  );
  return (
    plan: AudiobookClipPlan(
      audioFileIndex: result.audioFileIndex,
      globalStartMs: result.globalStartMs,
      globalEndMs: result.globalEndMs,
      cueSpans: result.cueSpans,
      selectionEmphasis: selectionEmphasis,
      imagesByCueIndex: imagesByCueIndex,
    ),
    range: planRange,
  );
}

/// 画面样式：跟随阅读器的主题色、写排方向、字号、行高与振假名显示方式。
class AudiobookClipStyle {
  const AudiobookClipStyle({
    required this.background,
    required this.foreground,
    required this.highlight,
    this.vertical = false,
    this.baseFontSize = 22,
    this.lineHeight = 1.65,
    this.furigana = AudiobookClipFurigana.shown,
    this.contentLanguage,
  });

  final Color background;
  final Color foreground;

  /// 逐句高亮跟随色（TODO-1013）：阅读器正文跟读高亮的同一个颜色。
  final Color highlight;
  final bool vertical;
  final double baseFontSize;
  final double lineHeight;
  final AudiobookClipFurigana furigana;
  final String? contentLanguage;
}

/// 阅读器当前主题色 [colors] 与排版设置 [settings]（null = 默认值）对应的画面样式。
AudiobookClipStyle audiobookClipStyleFor({
  required ReaderThemeColors colors,
  required ReaderSettings? settings,
  required String? contentLanguage,
}) => AudiobookClipStyle(
  background: colors.bg,
  foreground: colors.fg,
  highlight: colors.sentenceAudioHighlight,
  vertical: settings?.writingMode.startsWith('vertical') ?? false,
  baseFontSize: settings?.fontSize ?? 22,
  lineHeight: settings?.lineHeight ?? 1.65,
  furigana: audiobookClipFuriganaFor(settings?.furiganaMode ?? 'off'),
  contentLanguage: contentLanguage,
);

/// 失败在哪一步（原因已写进日志）。
enum AudiobookClipPipelineFailure { audioClip, textRender, jpegEncode, synth }

/// 成功带 [videoPath]（归调用方交付后清理），失败带 [failure]。
class AudiobookClipPipelineResult {
  const AudiobookClipPipelineResult.success(String this.videoPath)
    : failure = null;
  const AudiobookClipPipelineResult.failed(
    AudiobookClipPipelineFailure this.failure,
  ) : videoPath = null;

  final String? videoPath;
  final AudiobookClipPipelineFailure? failure;
}

/// 合成一段片段视频到 `[basePath].mp4`：裁音频（[extractAudioSegmentViaFfmpeg]）→ 画面
/// 离屏渲染（[renderAudiobookClipFramesViaWebView]，横竖排同一个 HTML 渲染器）→ 图 + 音频
/// 合成。有 [plan] 时先走逐句高亮的序列帧，失败回退同一组文字的静态卡；没有 [plan] 时
/// 画面是 [text]、窗口是 [startMs]..[endMs]。中间产物无论成败都清掉，失败时成品也清掉。
Future<AudiobookClipPipelineResult> synthAudiobookClip({
  required String text,
  required AudiobookTrackInput? input,
  required int startMs,
  required int endMs,
  required AudiobookClipPlan? plan,
  required AudiobookClipStyle style,
  required String basePath,
}) async {
  // 输出 .aac（adts）：句子音频的既有容器，兼容 Linux 系统 / 外部 ffmpeg。
  final File audioClip = File('$basePath.aac');
  final File imageFile = File('$basePath.jpg');
  // TODO-2357：**全平台 H.264** + .mp4，无编码器平台分支。
  final File videoFile = File('$basePath.mp4');
  final Directory framesDir = Directory('${basePath}_frames');
  bool succeeded = false;
  try {
    // 动态多句时裁**整段** [globalStart, globalEnd]；否则裁单句窗口。
    final int clipStartMs = plan?.globalStartMs ?? startMs;
    final int clipEndMs = plan?.globalEndMs ?? endMs;
    // BUG-1320：超时随片段时长缩放（3 分钟托底 + 1×时长余量），长片段不被误杀。
    final Duration synthTimeout = Duration(
      milliseconds: 3 * 60 * 1000 + (clipEndMs - clipStartMs),
    );
    final String? clipPath = input == null
        ? null
        : await extractAudioSegmentViaFfmpeg(
            inputPath: input.input,
            httpHeaders: input.headers,
            startMs: clipStartMs,
            endMs: clipEndMs,
            outputPath: audioClip.path,
          );
    if (clipPath == null) {
      ErrorLogService.instance.log(
        'ReaderFushi.exportClip.audioClipFailed',
        'extractAudioSegmentViaFfmpeg returned null '
            '(startMs=$clipStartMs, endMs=$clipEndMs, '
            'durationMs=${clipEndMs - clipStartMs}, '
            'hasInput=${input != null})',
        StackTrace.current,
      );
      return const AudiobookClipPipelineResult.failed(
        AudiobookClipPipelineFailure.audioClip,
      );
    }

    // 拍板 GQoBc2cIjq：画面文字与音频同源——有计划时卡片（动态逐帧与其失败后的静态
    // 回退）都显示同一组 cue 文本；无计划时才用选区文本。
    final String cardText = plan == null
        ? text
        : audiobookClipCardText(plan.cueSpans);
    final List<AudiobookClipTextSegment> segments =
        plan?.segments ??
        <AudiobookClipTextSegment>[AudiobookClipTextSegment(text: text)];
    final AudiobookClipTextLayout layout = computeClipTextLayout(
      textLength: cardText.runes.length,
      baseFontSize: style.baseFontSize,
      vertical: style.vertical,
      lineHeight: style.lineHeight,
      background: style.background,
      foreground: style.foreground,
      highlight: style.highlight,
      furigana: style.furigana,
      contentLanguage: style.contentLanguage,
    );

    if (plan != null) {
      final bool dynamicOk = await _synthDynamicClipVideo(
        plan: plan,
        segments: segments,
        layout: layout,
        framesDir: framesDir,
        audioClip: File(clipPath),
        videoFile: videoFile,
        timeout: synthTimeout,
      );
      if (dynamicOk) {
        succeeded = true;
        return AudiobookClipPipelineResult.success(videoFile.path);
      }
      ErrorLogService.instance.log(
        'ReaderFushi.exportClip.dynamicFallback',
        'dynamic multi-cue clip synth failed, falling back to static '
            '(cues=${plan.cueSpans.length})',
        StackTrace.current,
      );
    }

    // 静态回退：整段句子一张图（不高亮）+ `-loop 1` 单图合成。与动态画面同一份
    // segments、同一个 HTML 渲染器，文字与振假名不因回退而变。
    final Uint8List? pngBytes = await renderAudiobookClipStillViaWebView(
      segments: segments,
      layout: layout,
    );
    if (pngBytes == null) {
      ErrorLogService.instance.log(
        'ReaderFushi.exportClip.textRenderFailed',
        'renderAudiobookClipStillViaWebView returned null (text="$text")',
        StackTrace.current,
      );
      return const AudiobookClipPipelineResult.failed(
        AudiobookClipPipelineFailure.textRender,
      );
    }
    // BUG-543 的 JPEG 输入契约；TODO-1167：编码在后台 isolate，不阻塞 UI。
    final Uint8List? jpgBytes = await encodeClipTextFrameAsJpgAsync(pngBytes);
    if (jpgBytes == null) {
      ErrorLogService.instance.log(
        'ReaderFushi.exportClip.jpgEncodeFailed',
        'encodeClipTextFrameAsJpgAsync returned null '
            '(pngLen=${pngBytes.length}, text="$text")',
        StackTrace.current,
      );
      return const AudiobookClipPipelineResult.failed(
        AudiobookClipPipelineFailure.jpegEncode,
      );
    }
    await imageFile.writeAsBytes(jpgBytes);

    final AudiobookClipSynthResult synth =
        await synthAudiobookClipVideoViaFfmpeg(
          imagePath: imageFile.path,
          audioPath: clipPath,
          outputPath: videoFile.path,
          // BUG-2940：时长取裁音频用的同一对毫秒值，不靠 `-shortest`。
          durationMs: clipEndMs - clipStartMs,
          width: layout.width,
          height: layout.height,
          timeout: synthTimeout,
        );
    if (!synth.isSuccess || synth.outputPath == null) {
      ErrorLogService.instance.log(
        'ReaderFushi.exportClip.synthFailed',
        'video synth failed: ${synth.failure} ${synth.detail ?? ''}',
        StackTrace.current,
      );
      return const AudiobookClipPipelineResult.failed(
        AudiobookClipPipelineFailure.synth,
      );
    }
    succeeded = true;
    return AudiobookClipPipelineResult.success(videoFile.path);
  } finally {
    await deleteAudiobookClipTemp(audioClip);
    await deleteAudiobookClipTemp(imageFile);
    await deleteAudiobookClipTemp(framesDir);
    if (!succeeded) await deleteAudiobookClipTemp(videoFile);
  }
}

/// TODO-1115 动态逐帧高亮：按 [plan] 的 cue 列表批量渲「整段文本 + 逐句高亮」序列帧
/// 到 [framesDir]，再用 image2 序列帧 + 完整音频合成 [videoFile]。全程成功返回 true；
/// 任一步失败返回 false（调用方回退单句静态）。
///
/// 每句只渲一次 PNG（去重），后台 isolate 编码为 JPEG 母帧落盘（encodeClipTextFrameAsJpgAsync，
/// BUG-543 + TODO-1167），再按帧计划里各 [ClipFrameSpec.frameCount] 从母帧复制成连续帧
/// 编号，喂给 image2 demuxer（`frame_%04d.jpg`），从而复刻「逐句高亮跟随」时间轴。
Future<bool> _synthDynamicClipVideo({
  required AudiobookClipPlan plan,
  required List<AudiobookClipTextSegment> segments,
  required AudiobookClipTextLayout layout,
  required Directory framesDir,
  required File audioClip,
  required File videoFile,
  required Duration timeout,
}) async {
  // BUG-713（用户回访「导出片段高亮进度慢了」根因·帧量化残差）：逐句高亮切换被帧
  // 率量化到 Δ=1000/fps 的网格上。clipFramePlan 用帧中心（round）采样后，句起点 S 的
  // 高亮在视频时刻 round(S/Δ)·Δ 出现，与锁定音频对称误差 ≤Δ/2——12fps 下 Δ≈83ms、
  // 约一半 cue 的高亮晚最多 42ms（>人眼音画同步阈值 ≈45ms 的边缘，主观「滞后」）。
  // TODO-1147(floor→早)/TODO-1256(round→对称) 三次改采样都只在 ±Δ 里挪，没动 Δ 本身。
  // 真正的杠杆是 Δ=1000/fps：母帧按去重的 highlightCueIndex 逐句只渲一次（渲染开销
  // = O(不同句数)，与 fps 无关，见下方 distinctIndices），提 fps 只多廉价的 JPEG 母帧
  // 复制 + ffmpeg 帧，不增内存（TODO-1167 流式，任一时刻只驻一帧）。24fps →
  // Δ≈41.7ms → 最大滞后 ≤20.8ms，两个方向都降到不可感知，从根上消除来回震荡。
  // BUG-1320：上限放宽到 300s 后按总帧数预算收敛 fps（clipExportFps，≤120s 恒 24）。
  final int fps = clipExportFps(
    durationMs: plan.globalEndMs - plan.globalStartMs,
  );
  // 帧计划：每帧此刻高亮哪一句（相邻同句合并计数）。
  final List<AudioCue> planCues = plan.cueSpans
      .map(
        (AudiobookClipCueSpan s) => AudioCue()
          ..bookKey = ''
          ..chapterHref = ''
          ..sentenceIndex = 0
          ..textFragmentId = ''
          ..text = s.text
          ..startMs = s.startMs
          ..endMs = s.endMs
          ..audioFileIndex = plan.audioFileIndex,
      )
      .toList(growable: false);
  final List<ClipFrameSpec> frames = clipFramePlan(
    cues: planCues,
    globalStartMs: plan.globalStartMs,
    globalEndMs: plan.globalEndMs,
    fps: fps,
  );
  if (frames.isEmpty) return false;

  // 去重要渲的高亮下标（每句只渲一次），再批量离屏渲 PNG。
  final List<int> distinctIndices = <int>[];
  for (final ClipFrameSpec spec in frames) {
    if (!distinctIndices.contains(spec.highlightCueIndex)) {
      distinctIndices.add(spec.highlightCueIndex);
    }
  }
  // TODO-1167 流式渲染（安卓 ANR/OOM 根因修复）：原实现先把**全部** N 帧 1080×1920
  // PNG 攒进 pngs 列表（竖排每帧还叠 8.3MB native 位图）→ native OOM，再在 UI isolate
  // 同步无 await 逐帧 encodeClipTextFrameAsJpg（2MP 解码+编码）→ 冻死主线程 ANR。
  // 改为逐帧回调：渲一帧 → 后台 isolate 编码 JPEG → 立刻落盘为「母帧」→ 释放该帧
  // PNG/JPEG，内存里任一时刻只驻留一帧。母帧按去重的 highlightCueIndex 命名（image2
  // 只认 frame_%04d.jpg，master_* 不会被序列 demuxer 命中），帧计划展开时再从母帧复制
  // 成连续编号 frame_%04d.jpg，复刻「逐句高亮跟随」时间轴。横排/竖排同一回调路径同治。
  //
  // BUG-543：两端 ffmpeg 都无 png decoder 但有 mjpeg decoder，故母帧统一为 JPEG
  // （encodeClipTextFrameAsJpgAsync），下游 image2 序列帧契约不变。
  await framesDir.create(recursive: true);
  final Map<int, String> masterJpgPathByIndex = <int, String>{};
  bool frameFailed = false;
  Future<bool> onFrame(int highlightIndex, Uint8List? png) async {
    if (png == null) {
      frameFailed = true;
      return false; // 任一句渲染失败 → 停止渲染，回退单句静态。
    }
    final Uint8List? jpg = await encodeClipTextFrameAsJpgAsync(png);
    if (jpg == null) {
      frameFailed = true;
      return false; // 帧重编码失败 → 回退单句静态。
    }
    final String masterPath = p.join(
      framesDir.path,
      'master_$highlightIndex.jpg',
    );
    await File(masterPath).writeAsBytes(jpg);
    masterJpgPathByIndex[highlightIndex] = masterPath;
    return true;
  }

  // 横排 / 竖排同一个 HTML 渲染器（振假名照阅读器 <ruby> 画）；任一帧为 null 即
  // onFrame 返回 false，整条动态路径判失败、回退静态卡。
  await renderAudiobookClipFramesViaWebView(
    segments: segments,
    layout: layout,
    highlightIndices: distinctIndices,
    onFrame: onFrame,
  );
  if (frameFailed) return false;

  // 落盘序列帧：按帧计划从母帧复制成连续编号 frame_0000.jpg, frame_0001.jpg ...
  int frameNo = 0;
  for (final ClipFrameSpec spec in frames) {
    final String? masterPath = masterJpgPathByIndex[spec.highlightCueIndex];
    if (masterPath == null) return false;
    final File master = File(masterPath);
    for (int i = 0; i < spec.frameCount; i++) {
      final String name = 'frame_${frameNo.toString().padLeft(4, '0')}.jpg';
      await master.copy(p.join(framesDir.path, name));
      frameNo += 1;
    }
  }
  if (frameNo == 0) return false;

  // image2 序列帧 + 完整音频 → H.264 .mp4。
  final AudiobookClipSynthResult synth =
      await synthAudiobookClipFrameSeqVideoViaFfmpeg(
        framesDir: framesDir.path,
        audioPath: audioClip.path,
        outputPath: videoFile.path,
        // BUG-2940：帧计划与音频裁剪是同一对毫秒值（见 synthAudiobookClip）。
        durationMs: plan.globalEndMs - plan.globalStartMs,
        width: layout.width,
        height: layout.height,
        fps: fps,
        // TODO-2357：全平台 libx264，帧间压缩把逐句高亮的重复帧
        // 压到近零；色度统一 yuv420p（编码器内定）。
        timeout: timeout,
      );
  if (!synth.isSuccess || synth.outputPath == null) {
    debugPrint(
      '[ReaderFushi] export-clip dynamic synth failed: '
      '${synth.failure} ${synth.detail ?? ''}',
    );
    ErrorLogService.instance.log(
      'ReaderFushi.exportClip.dynamicSynthFailed',
      'dynamic seq video synth failed: ${synth.failure} '
          '${synth.detail ?? ''} (frames=$frameNo)',
      StackTrace.current,
    );
    return false;
  }
  return true;
}

/// 删掉管线自己写的临时文件 / 序列帧目录；删不掉不影响结果，只记日志。
Future<void> deleteAudiobookClipTemp(FileSystemEntity entity) async {
  try {
    if (await entity.exists()) await entity.delete(recursive: true);
  } on FileSystemException catch (e, stack) {
    ErrorLogService.instance.log('ReaderFushi.exportClip.cleanup', e, stack);
  }
}
