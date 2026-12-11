import 'dart:io';
import 'dart:typed_data';

// BUG-835：extractFfmpegFailureReason 的正准实现在 ffmpeg_backend.dart（与
// FfmpegBackend 同层），直接从这里取，不再经 video_clip_exporter 转口。
import 'package:fushi_engine/media/image_kernels.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_engine/utils/misc/synchronized_video_exporter.dart'
    show missingMuxedVideoAndAudio;
import 'package:fushi/src/media/audiobook/lyrics_cue_text.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/epub/epub_book.dart' show EpubRubyAnnotation;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

/// TODO-945 M1：把「有声书查词选区 → 整句 cue 区间」的边界判定抽成纯函数，方便单测
/// 覆盖所有兜底分支（空选区 / 纯外字 / 跨章 / 跨音频文件），并让弹窗入口只负责收集
/// 输入 + 按结果路由（导出 / toast）。
///
/// 这里**不**做任何 ffmpeg / 视频合成（留给 M2-M5）；M1 仅把选区扩成单 cue / 单文件的
/// [AudioPlaybackRange] 并暴露所有无法导出的边界。

/// 选区 → 整句 cue 区间的分类结果（M1）。
enum AudiobookClipBoundaryKind {
  /// 选中文本为空（含纯外字图选区：JS 端选区文本会剔除 gaiji 图，纯外字 → 空文本）。
  emptySelection,

  /// 本书没有可用音频文件（无声书 / 控制器未就绪）。无音频不可能裁片段。
  noAudio,

  /// 选区命中文本，但 `_sentenceAudioRangeFor` 解析不出可裁区间。
  ///
  /// 实测覆盖两类：①跨章选区——cue 解析落空（`miningSentenceAudioRange` 返回 null）；
  /// ②跨音频文件选区——helper 天生只返回**单个** `audioFileIndex`，跨文件时只会落在
  /// 它命中的那一段或返回 null，永远不会拼出跨文件区间。两类在 M1 都走兜底提示，不导出。
  unsupportedRange,

  /// BUG-1320：区间有效但超时长上限 [kAudiobookClipMaxDurationMs]。此前该情况被并进
  /// [unsupportedRange]，用户看到的却是「跨章或跨音频文件」——同章长选区被误报跨章。
  /// 分类层必须把「太长」与「解析不出」分开，调用方才能给出诚实文案。
  tooLong,

  /// 可导出：拿到单 cue / 单文件的有效区间。
  exportable,
}

/// D4：片段视频时长安全上限（单一真相源，单句/多句两条分类路径共用）。
///
/// BUG-1320：从 120s 提到 300s——上限最初防的是「巨型编码」：移动端彼时只有 MJPEG
/// （帧内 JPEG，30 秒 ≈ 200MB）。桌面 H.264（BUG-809）与移动 MPEG-4（BUG-1322）都有
/// 帧间压缩后，逐句高亮的大量重复帧压到近零字节，体积不再是约束；剩余成本（序列帧
/// 落盘数、编码时长）由 [clipExportFps] 的总帧数预算与合成超时随时长缩放兜住。
/// ⚠️ 改这个值必须同步 `audiobook_export_clip_too_long` 的 i18n 文案（写死「5 分钟」）。
const int kAudiobookClipMaxDurationMs = 300 * 1000;

/// 动态逐句高亮导出的帧率：按片段时长收敛，总帧数封顶。
///
/// BUG-713 把 fps 提到 24（Δ≈41.7ms，高亮量化误差降到不可感知）；BUG-1320 上限放宽到
/// 300s 后，24fps × 300s = 7200 帧序列帧落盘（每帧一张整幅 JPEG 复制）会把临时盘吃到
/// GB 级。这里以 **120s×24fps=2880 帧**（提限前的既有最坏情况）为总帧数预算：短片段
/// 保持 24fps 的高亮精度，长片段按预算逐级降 fps（300s → 9fps，Δ≈111ms——长片段
/// 里可感知但可接受，换来的是导出根本可能）。纯函数、可单测。
int clipExportFps({
  required int durationMs,
  int maxFps = 24,
  int minFps = 6,
  int maxFrames = 2880,
}) {
  if (durationMs <= 0) {
    return maxFps;
  }
  final int byBudget = (maxFrames * 1000 / durationMs).floor();
  return byBudget.clamp(minFps, maxFps);
}

/// 选区 → 整句 cue 区间的判定结果（M1，纯数据）。
class AudiobookClipBoundaryResult {
  const AudiobookClipBoundaryResult({required this.kind, this.range});

  final AudiobookClipBoundaryKind kind;

  /// 仅当 [kind] == [AudiobookClipBoundaryKind.exportable] 时非空，且
  /// `audioFileIndex` 已校验落在 [0, audioFileCount)。
  final AudioPlaybackRange? range;

  bool get isExportable => kind == AudiobookClipBoundaryKind.exportable;
}

/// 把「选中文本 + 整句音频区间 + 音频文件数」分类成 M1 的可导出 / 兜底结果。
///
/// 入参语义：
/// - [selectedText]：弹窗当前选中的词/片段文本（JS 端已剔除外字图；纯外字 → 空串）。
/// - [audioFileCount]：本会话可用音频文件数（控制器 `audioFiles?.length`，无音频传 0）。
/// - [sentenceRange]：`_sentenceAudioRangeFor(...)` 已算出的单 cue / 单文件区间（可空）。
///
/// 判定顺序固定（先空选区 → 再无音频 → 再无区间 → 再超时长 → 否则可导出），保证每个
/// 分支互斥、可被单测逐一命中。**不**在这里访问任何可变 reader 状态，便于纯函数测试。
///
/// BUG-1320：超 [maxDurationMs] 从 [AudiobookClipBoundaryKind.unsupportedRange] 拆成
/// [AudiobookClipBoundaryKind.tooLong]——「太长」与「跨章/跨文件」是两种事实，共用文案
/// 会把同章长选区误报成跨章。上限判定收进分类层（此前散在 UI 层 D4 特判）。
AudiobookClipBoundaryResult classifyAudiobookClipSelection({
  required String selectedText,
  required int audioFileCount,
  required AudioPlaybackRange? sentenceRange,
  int maxDurationMs = kAudiobookClipMaxDurationMs,
}) {
  if (selectedText.trim().isEmpty) {
    return const AudiobookClipBoundaryResult(
      kind: AudiobookClipBoundaryKind.emptySelection,
    );
  }
  if (audioFileCount <= 0) {
    return const AudiobookClipBoundaryResult(
      kind: AudiobookClipBoundaryKind.noAudio,
    );
  }
  final AudioPlaybackRange? range = sentenceRange;
  if (range == null ||
      range.audioFileIndex < 0 ||
      range.audioFileIndex >= audioFileCount ||
      range.endMs <= range.startMs) {
    return const AudiobookClipBoundaryResult(
      kind: AudiobookClipBoundaryKind.unsupportedRange,
    );
  }
  if (range.endMs - range.startMs > maxDurationMs) {
    return const AudiobookClipBoundaryResult(
      kind: AudiobookClipBoundaryKind.tooLong,
    );
  }
  return AudiobookClipBoundaryResult(
    kind: AudiobookClipBoundaryKind.exportable,
    range: range,
  );
}

/// 阅读器动态片段导出的文本/字符窗。原生选区存在时它必须完整覆盖 sentence fallback，
/// 否则跨句选择会被当前句缓存悄悄收窄。
class AudiobookClipSelectionSpan {
  const AudiobookClipSelectionSpan({
    required this.text,
    required this.offset,
    required this.length,
  });

  final String text;
  final int? offset;
  final int? length;
}

AudiobookClipSelectionSpan resolveAudiobookClipSelectionSpan({
  required String? selectedText,
  required int? selectedOffset,
  required int? selectedLength,
  required String fallbackText,
  required int? fallbackOffset,
  required int? fallbackLength,
}) {
  final bool hasNativeSelection =
      selectedText != null &&
      selectedOffset != null &&
      selectedLength != null &&
      selectedLength > 0;
  return AudiobookClipSelectionSpan(
    text: hasNativeSelection ? selectedText : fallbackText,
    offset: hasNativeSelection ? selectedOffset : fallbackOffset,
    length: hasNativeSelection ? selectedLength : fallbackLength,
  );
}

/// 移动端系统分享的生产附件描述。AAC 是合成中间件，最终只暴露一份自带音轨的视频。
class AudiobookClipShareAttachment {
  const AudiobookClipShareAttachment({
    required this.path,
    required this.mimeType,
  });

  final String path;
  final String mimeType;
}

List<AudiobookClipShareAttachment> audiobookClipMobileShareAttachments({
  required String videoPath,
}) {
  // BUG-1322：移动端产物从 MJPEG/.mov 换 MPEG-4/.mp4 后，两端容器统一为 mp4，
  // mime 不再按编码器分叉。
  return <AudiobookClipShareAttachment>[
    AudiobookClipShareAttachment(path: videoPath, mimeType: 'video/mp4'),
  ];
}

// ─────────────────────────────────────────────────────────────────────────
// TODO-1115 多句连读 + 逐句高亮跟随：把「多句 cue 列表 + 全局裁剪窗口」分类成可导出
// 结果。沿用 [classifyAudiobookClipSelection] 的时长上限与单文件约束；多句按**全局
// 时长**判上限（首句 head-padded start .. 末句 tail-padded end）。
// ─────────────────────────────────────────────────────────────────────────

/// 多句片段里的一句：画面文本（含振假名）+ 该句在音频文件内的起止 ms（用于逐句
/// 高亮 / 帧计划）。
class AudiobookClipCueSpan {
  const AudiobookClipCueSpan({
    required this.text,
    required this.startMs,
    required this.endMs,
    this.rubies = const <EpubRubyAnnotation>[],
  });

  final String text;
  final int startMs;
  final int endMs;

  /// [text] 里的振假名（区间相对 [text]、互不重叠、按序）。画面文本取自 EPUB 正文
  /// 时由 [withAudiobookClipBookText] 带上；字幕文本（无正文可查）为空。
  final List<EpubRubyAnnotation> rubies;
}

/// 把画面文本换成 EPUB 正文（`LyricsCueTextResolver.resolveClipSegments` 的结果，
/// 与 [spans] 同下标），起止 ms 不变。
///
/// 画面文本的单一真相源是**书里的正文**：cue.text 是对齐用的听写稿，没有 ruby、
/// 标点常与原书不同，用户报「导出视频少了振假名」的根因就是画面直接排的 cue.text。
/// [bookTexts] 为 null（解不出正文）或长度对不上时原样返回 [spans]。
List<AudiobookClipCueSpan> withAudiobookClipBookText(
  List<AudiobookClipCueSpan> spans,
  List<LyricsCueText>? bookTexts,
) {
  if (bookTexts == null || bookTexts.length != spans.length) return spans;
  return <AudiobookClipCueSpan>[
    for (int i = 0; i < spans.length; i++)
      AudiobookClipCueSpan(
        text: bookTexts[i].text,
        startMs: spans[i].startMs,
        endMs: spans[i].endMs,
        rubies: bookTexts[i].rubies,
      ),
  ];
}

/// 纯函数：把原始 cue span 转成导出用 [AudiobookClipCueSpan]，并应用 A/V 偏移
/// [delayMs]（TODO-1147 用户回访「高亮迟钝」第二根因·时基不一致）。
///
/// 时基契约：导出音频窗口（`clipExportGlobalRange`）已被 `_shiftRange` 平移
/// +delayMs——播放侧 `effectiveMs = pos - delayMs` 的镜像，即 cue 在音频里真实
/// 出现于 `startMs + delayMs`。帧计划（`clipFramePlan`）拿这个**已平移**的窗口当
/// 时间轴，cue 起止若不同步平移，逐句高亮整体偏移 delayMs（delay<0 时表现为固定
/// 迟钝、delay>0 时固定提前）。clamp 语义镜像 `_shiftRange`：起点不下穿 0，终点恒
/// > 起点。
List<AudiobookClipCueSpan> clipCueSpansWithDelay({
  required List<AudioCue> span,
  required int delayMs,
}) {
  return span
      .map((AudioCue c) {
        final int startMs = (c.startMs + delayMs).clamp(0, 1 << 30);
        final int endMs = (c.endMs + delayMs).clamp(startMs + 1, 1 << 30);
        return AudiobookClipCueSpan(
          text: c.text,
          startMs: startMs,
          endMs: endMs,
        );
      })
      .toList(growable: false);
}

// ─────────────────────────────────────────────────────────────────────────
// 拍板 GQoBc2cIjq（选 b，取代 BUG-968「不一致绝不渲字幕文本」契约）：片段画面
// 恒显示**覆盖这段音频的完整 cue 文本**并逐句高亮——音频按 cue 窗口裁，画面就必须
// 是同一组 cue，音画才一致。旧契约在字幕措辞 / cue 宽于选区时降级成「只渲选区的
// 静态卡」，于是出现「画面一句话不动、音轨却是好几句」。选区在画面里不再是全部
// 文字时，用 [audiobookClipSelectionEmphasis] 求出它落在各句里的范围加强调。
// ─────────────────────────────────────────────────────────────────────────

/// 某一句（一个 cue 段）文本里要强调的半开区间 `[start, end)`，单位是该句原文的
/// UTF-16 code unit 下标（与 `String.substring` 同一坐标）。
class AudiobookClipEmphasisRange {
  const AudiobookClipEmphasisRange({required this.start, required this.end})
    : assert(start >= 0),
      assert(end > start);

  final int start;
  final int end;

  @override
  bool operator ==(Object other) =>
      other is AudiobookClipEmphasisRange &&
      other.start == start &&
      other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'AudiobookClipEmphasisRange($start, $end)';
}

/// 片段卡片文本：覆盖整段音频窗的 cue 文本按序拼接。动态逐帧卡与动态失败后的静态
/// 回退卡共用这一个真相源，保证任何一条路径画面上的字都与裁出的音频是同一组 cue。
String audiobookClipCardText(List<AudiobookClipCueSpan> cueSpans) =>
    cueSpans.map((AudiobookClipCueSpan span) => span.text).join();

/// 把用户选区定位到各 cue 句文本里，返回与 [cueTexts] 同下标对齐的强调区间（null =
/// 该句不强调）。
///
/// - cue 文本与选区（去空白后）完全一致：选区就是整张卡，强调没有信息量，全部 null。
/// - 选区（去空白后）是 cue 拼接文本的子串（cue 宽于选区，粗对齐常见）：按第一次出现
///   的位置映射回各句原文下标，跨句时每句各得一段。
/// - 字幕措辞与选区对不上、找不到子串：全部 null——画面照样显示完整 cue 文本（与音频
///   一致），只是不画强调，绝不按字符比例臆测位置。
List<AudiobookClipEmphasisRange?> audiobookClipSelectionEmphasis({
  required String selectedText,
  required List<String> cueTexts,
}) {
  final List<AudiobookClipEmphasisRange?> none =
      List<AudiobookClipEmphasisRange?>.filled(cueTexts.length, null);
  final RegExp whitespace = RegExp(r'\s');
  final String selection = selectedText.replaceAll(RegExp(r'\s+'), '');
  if (selection.isEmpty || cueTexts.isEmpty) return none;

  // 去空白后的拼接文本，以及每个 code unit 回指的 (句下标, 句内原文下标)。
  final StringBuffer joined = StringBuffer();
  final List<int> segOf = <int>[];
  final List<int> rawOf = <int>[];
  for (int seg = 0; seg < cueTexts.length; seg++) {
    final String text = cueTexts[seg];
    for (int i = 0; i < text.length; i++) {
      final String unit = text[i];
      if (whitespace.hasMatch(unit)) continue;
      joined.write(unit);
      segOf.add(seg);
      rawOf.add(i);
    }
  }
  final String cueText = joined.toString();
  if (cueText == selection) return none;
  final int at = cueText.indexOf(selection);
  if (at < 0) return none;

  final List<int?> starts = List<int?>.filled(cueTexts.length, null);
  final List<int?> ends = List<int?>.filled(cueTexts.length, null);
  for (int k = at; k < at + selection.length; k++) {
    final int seg = segOf[k];
    starts[seg] ??= rawOf[k];
    ends[seg] = rawOf[k] + 1;
  }
  return <AudiobookClipEmphasisRange?>[
    for (int seg = 0; seg < cueTexts.length; seg++)
      starts[seg] == null
          ? null
          : AudiobookClipEmphasisRange(start: starts[seg]!, end: ends[seg]!),
  ];
}

/// 把一句文本按强调区间切成连续片段（渲染层共用：Flutter 横排 TextSpan 与 WebView
/// 竖排 `<span>` 都从这里取，保证两套渲染强调的是同一段字）。[emphasis] 为 null 或
/// 越界时整句一段、不强调。
List<({String text, bool emphasized})> splitAudiobookClipEmphasis(
  String text,
  AudiobookClipEmphasisRange? emphasis,
) {
  if (emphasis == null || emphasis.end > text.length || text.isEmpty) {
    return <({String text, bool emphasized})>[(text: text, emphasized: false)];
  }
  return <({String text, bool emphasized})>[
    if (emphasis.start > 0)
      (text: text.substring(0, emphasis.start), emphasized: false),
    (text: text.substring(emphasis.start, emphasis.end), emphasized: true),
    if (emphasis.end < text.length)
      (text: text.substring(emphasis.end), emphasized: false),
  ];
}

/// 多句片段导出的分类结果（纯数据）。
///
/// [kind] 复用 [AudiobookClipBoundaryKind]：emptySelection / noAudio /
/// unsupportedRange / exportable，语义同单句版。exportable 时 [cueSpans] 非空且
/// 已按 startMs 升序、同一 [audioFileIndex]，[globalStartMs]/[globalEndMs] 是整段
/// 完整音频的裁剪窗口（首句 head-padded start .. 末句 tail-padded end）。
/// TODO-1127：把从阅读器选区抽取到的 EPUB 插图按归一化文档偏移分配到各 cue 段（插图
/// 渲在其归属 cue 文本之后）。纯函数、可单测，与 [classifyAudiobookClipMultiCue] 解耦。
///
/// - [cueNormStarts]：每个 cue 段的 `normCharStart`（整书归一化字符偏移，跟
///   `SasayakiFragment.normCharStart` 同基准）；无法解码归一化偏移的 cue 传 `null`——
///   不作为归属锚点。长度必须与 cue 段数一致。
/// - [images]：抽取到的插图，每张带 [normOffset]（该图在 DOM 文档序里的归一化位置，由
///   JS `nativeSelectionImages` 用图片相邻文本节点算出）+ 载荷 [bytes]。
///
/// 归属规则：一张图挂到「归一化起点 `<=` 图片 normOffset 的最后一个 cue」之后——即这张
/// 图在 DOM 里出现在该句文本之后、下一句之前，正是「选区中间夹图」的相对顺序。没有任何
/// cue 起点 `<=` 图片偏移（图在所有 cue 之前，或所有 cue 都无法解码偏移）时兜底挂到第 0
/// 段最前，**绝不丢图**。多张图先按 normOffset 升序，保持文档序稳定。
///
/// 返回 `length == cueNormStarts.length` 的 `List<List<Uint8List>>`：第 i 项是第 i 个 cue
/// 段之后要渲的插图字节列表（顺序即文档序）。
List<List<Uint8List>> assignClipImagesToCues({
  required List<int?> cueNormStarts,
  required List<({int normOffset, Uint8List bytes})> images,
}) {
  final int cueCount = cueNormStarts.length;
  final List<List<Uint8List>> assigned = List<List<Uint8List>>.generate(
    cueCount,
    (_) => <Uint8List>[],
    growable: false,
  );
  if (cueCount == 0) return assigned;
  final List<({int normOffset, Uint8List bytes})> sorted =
      List<({int normOffset, Uint8List bytes})>.of(images)..sort(
        (
          ({int normOffset, Uint8List bytes}) a,
          ({int normOffset, Uint8List bytes}) b,
        ) => a.normOffset.compareTo(b.normOffset),
      );
  for (final ({int normOffset, Uint8List bytes}) image in sorted) {
    int target = 0; // 兜底：图在所有 cue 之前 / 无可用锚点 → 挂最前一段，绝不丢。
    for (int i = 0; i < cueCount; i++) {
      final int? start = cueNormStarts[i];
      if (start != null && start <= image.normOffset) target = i;
    }
    assigned[target].add(image.bytes);
  }
  return assigned;
}

class AudiobookClipMultiCueResult {
  const AudiobookClipMultiCueResult({
    required this.kind,
    this.audioFileIndex = -1,
    this.globalStartMs = 0,
    this.globalEndMs = 0,
    this.cueSpans = const <AudiobookClipCueSpan>[],
  });

  final AudiobookClipBoundaryKind kind;
  final int audioFileIndex;
  final int globalStartMs;
  final int globalEndMs;
  final List<AudiobookClipCueSpan> cueSpans;

  bool get isExportable => kind == AudiobookClipBoundaryKind.exportable;
}

/// 把「选中文本 + 多句 cue 列表 + 全局裁剪窗口 + 音频文件数」分类成多句可导出结果。
///
/// [globalRange] 是 [miningSentenceAudioRange]（含 head/tail padding + A/V 偏移）算出的
/// 整段完整音频窗口——**单一真相源**，多句路径不再自己拼窗口，避免与音频裁剪窗口漂移。
/// [cueStartEndMs] 是每句 `(text, startMs, endMs)`（原始 cue，未加 padding），供逐句高亮。
///
/// 判定顺序与单句版一致（空选区 → 无音频 → 无区间 → 超时长 → 否则可导出）。多句按
/// **全局时长**判上限 [maxDurationMs]；超限归 [AudiobookClipBoundaryKind.tooLong]
/// （BUG-1320：与「解析不出区间」分开，调用方据此给诚实文案）。
AudiobookClipMultiCueResult classifyAudiobookClipMultiCue({
  required String selectedText,
  required int audioFileCount,
  required AudioPlaybackRange? globalRange,
  required List<AudiobookClipCueSpan> cueSpans,
  int maxDurationMs = kAudiobookClipMaxDurationMs,
}) {
  if (selectedText.trim().isEmpty) {
    return const AudiobookClipMultiCueResult(
      kind: AudiobookClipBoundaryKind.emptySelection,
    );
  }
  if (audioFileCount <= 0) {
    return const AudiobookClipMultiCueResult(
      kind: AudiobookClipBoundaryKind.noAudio,
    );
  }
  if (globalRange == null ||
      cueSpans.isEmpty ||
      globalRange.audioFileIndex < 0 ||
      globalRange.audioFileIndex >= audioFileCount ||
      globalRange.endMs <= globalRange.startMs) {
    return const AudiobookClipMultiCueResult(
      kind: AudiobookClipBoundaryKind.unsupportedRange,
    );
  }
  if (globalRange.endMs - globalRange.startMs > maxDurationMs) {
    return const AudiobookClipMultiCueResult(
      kind: AudiobookClipBoundaryKind.tooLong,
    );
  }
  return AudiobookClipMultiCueResult(
    kind: AudiobookClipBoundaryKind.exportable,
    audioFileIndex: globalRange.audioFileIndex,
    globalStartMs: globalRange.startMs,
    globalEndMs: globalRange.endMs,
    cueSpans: List<AudiobookClipCueSpan>.unmodifiable(cueSpans),
  );
}

/// BUG-1320：多句分类结果 → 应当**透传给单句分类器**的音频窗口。
///
/// 调度层（`_buildAudiobookClipPlan` / `_exportAudiobookClip`）此前用一个 `return null`
/// 把两种完全不同的事实压成同一个信号：
/// - 「结构上根本没解析出窗口」（emptySelection / noAudio / unsupportedRange）；
/// - 「窗口解析出来了，只是超过时长上限」（[AudiobookClipBoundaryKind.tooLong]）。
///
/// 于是超长多句选区回落到 `_currentSentenceAudioRange()` 的**单句锚**：要么静默导出
/// 「整段文字的卡片 + 只有一句声音」，要么单句锚也解析不出而弹出误导的「跨章或跨音频
/// 文件」——这正是用户报的「电脑上较长片段导出会说跨章」。把分类层拆出 tooLong 枚举
/// 并不能修它，因为信号在到达分类层之前就已经被销毁了。
///
/// 修法不是加一条信号通道，而是**不再销毁数据**：tooLong 时把超限窗口原样透出去，
/// 单句分类器拿到同一个 >上限 的窗口会自行判成 [AudiobookClipBoundaryKind.tooLong]，
/// 直接走诚实文案分支——调用侧零新增分支。返回 null 才表示「回落单句锚」。
AudioPlaybackRange? audiobookClipPlanRange({
  required AudiobookClipBoundaryKind kind,
  required AudioPlaybackRange? globalRange,
}) {
  switch (kind) {
    case AudiobookClipBoundaryKind.exportable:
    case AudiobookClipBoundaryKind.tooLong:
      // 两者的窗口都是选区的真实音频范围，都必须透传：exportable 用来裁剪，
      // tooLong 用来让单句分类器复判出诚实的「太长」。
      return globalRange;
    case AudiobookClipBoundaryKind.emptySelection:
    case AudiobookClipBoundaryKind.noAudio:
    case AudiobookClipBoundaryKind.unsupportedRange:
      // 这三类多句路径压根没拿到可信窗口，回落单句锚是既有正确行为。
      return null;
  }
}

// ─────────────────────────────────────────────────────────────────────────
// TODO-945 M4：把文本图 + 音频片段（AAC）合成成一段短视频。
//
// 编码器**全平台统一** `libx264`（[_clipVideoCodecArgs]，TODO-2357），无平台分支：
// - 桌面：统一 FFmpeg（全组件构建，`tool/ffmpeg-unified/`）含 `libx264` + `mp4` muxer
//   （旧 ffmpeg-min 自 `e039cf760`（2026-07-07，TODO-1257）起也编入）。
// - 移动端：`third_party/ffmpeg_kit_next_flutter`（FFmpegKitNext，统一 FFmpeg）同样含
//   `libx264`（GPL 构建，与 Fushi 自身 GPL-3.0 一致）。
//   （历史实证，旧 ffmpeg-kit min AAR：`libavcodec.so` 含 `libx264` 精确串，
//   `--enable-openssl` / `tls_pin_sha256`（BUG-891 TLS 钉扎）未回退。）
// 历史（为什么曾经分流）：移动端此前是旧 ffmpeg-kit min 变体，无外部 GPL 库，只能退到 libavcodec 原生
// `mpeg4`（BUG-1322）。但 MPEG-4 Part 2 的 Simple/ASP 规格上限远低于本导出的 1080×1920，
// libavcodec 既不 clamp 也不写正确 profile/level → 严格硬件解码器有权拒绝，而 ffmpeg
// 仍 exit 0，形成**静默产出打不开的文件**（与更早 mjpeg/.mov 同型，BUG-809）。
// 两条路径都 `-c:a aac`；单图路径 `-loop 1`，序列帧路径 `-framerate`；时长都由输出 `-t` 定。
//
// ⚠️ 容器（D-MUXER，BUG-460）：`.mov`/`.mp4` 都需要能同时装视频+音频流的 mov/mp4
// muxer；旧精简 ffmpeg-min build（`--disable-everything`）原本只编入 adts/gif/mjpeg/
// image2 单流 muxer，写这类容器会 exit -22（EINVAL）。统一 FFmpeg 为全组件构建，
// mov/mp4 muxer 与 `aac_adtstoasc` bsf 均具备，这条限制已不成立（保留 mp4 容器是既有输出契约）。
// ─────────────────────────────────────────────────────────────────────────

/// 片段视频合成的失败原因。
enum AudiobookClipSynthFailure {
  /// 输入图片或音频缺失。
  inputMissing,

  /// ffmpeg 不可用（桌面无 CLI / 移动无 kit）。
  ffmpegUnavailable,

  /// ffmpeg 跑了但失败（非零退出 / 超时）。
  ffmpegFailed,

  /// ffmpeg 成功但没产出文件。
  outputMissing,
}

/// 片段视频合成结果（成功带输出路径，失败带原因 + ffmpeg 真因尾段）。
class AudiobookClipSynthResult {
  const AudiobookClipSynthResult._({
    required this.outputPath,
    required this.failure,
    this.detail,
  });

  const AudiobookClipSynthResult.success(String outputPath)
    : this._(outputPath: outputPath, failure: null);

  const AudiobookClipSynthResult.failure(
    AudiobookClipSynthFailure failure, {
    String? detail,
  }) : this._(outputPath: null, failure: failure, detail: detail);

  final String? outputPath;
  final AudiobookClipSynthFailure? failure;
  final String? detail;

  bool get isSuccess => outputPath != null && failure == null;
}

/// 纯函数：构建「静态图 + 音频 → H.264 .mp4 短视频」的 ffmpeg 参数表。可单测。
///
/// 关键参数与理由：
/// - `-f image2 -loop 1 -i img`：把单张 **JPEG** 图当无限循环视频流（静态画面）。显式
///   `-f image2`（image2 demuxer，统一 FFmpeg 全平台都含），避免依赖后缀嗅探。
/// - **为何 JPEG 而非 PNG（BUG-543，历史根因）**：旧移动端 ffmpeg-kit **min** 变体的
///   libavcodec **没有 png decoder**（AAR 实证：`.rodata` 有 `MJPEG decoder` / `gif
///   decoder` / `BMP decoder`，独缺 `PNG decoder`；运行时报 `Decoder (codec png) not
///   found` → 帧解不出 → `unspecified size` → 合成 exit 1）。旧桌面 ffmpeg-min 同样如此。
///   统一 FFmpeg 已含 png decoder，但静止文本帧仍统一喂 JPEG（既有输出契约，历史原因保留）。
/// - `-i audio`：音频输入。两输入默认映射（无显式 -map，单流无歧义）。
/// - 编码器（TODO-2357）：**全平台 `libx264`**，无平台分支（见 [_clipVideoCodecArgs]）。
///   移动端 ffmpeg-kit 已重编入 x264，此前的 mpeg4 回退（规格上限低于 1080×1920，
///   会静默产出解不了的文件）与更早的 mjpeg 均已废弃。
/// - `-c:a aac`：音频转 AAC（捆绑包唯一音频编码器，与桌面音频裁剪同源）。
/// - `-t [durationMs]`：输出时长 = 片段时长（调用方裁音频用的同一对毫秒值）。图是
///   无限 loop，必须有终点；**不用 `-shortest`**：移动端 ffmpeg-kit 是 FFmpeg 6.0，
///   它的 `-shortest` 同步队列遇到裸 ADTS 输入会坏——单图路径截不住无限图（实测固定
///   多出约 12.5 秒静音画面），序列帧路径整条音频被吞（0 个音频包、退出码 0，同
///   BUG-2940）。时长也不从 ADTS 文件反推：裸 ADTS 的时长是按码率估的。
/// - `-r [fps]`：低帧率（静态画面无需高帧率，省体积/编码时间）。
/// - `-vf scale=...:force_original_aspect_ratio=decrease,pad=...`：把图缩放进
///   [width]×[height] 并居中黑边填充，保证输出维度恒定且为偶数（yuv420p 要求）。
///
/// 注意 yuv420p 不接受奇数维度；[width]/[height] 由调用方传偶数（720×1280 天然偶数）。
/// [imagePath] 必须指向 JPEG 内容（调用方经 [encodeClipTextFrameAsJpg] 落盘 `.jpg`）。
List<String> buildFfmpegImageAudioToVideoArgs({
  required String imagePath,
  required String audioPath,
  required String outputPath,
  required int durationMs,
  int width = 1080,
  int height = 1920,
  int fps = 12,
}) {
  // pad 居中黑边：scale 先按比例缩进框内，再 pad 到精确 WxH（偶数维度安全）。
  final String filter =
      'scale=$width:$height:'
      'force_original_aspect_ratio=decrease,'
      'pad=$width:$height:(ow-iw)/2:(oh-ih)/2:color=black';
  return <String>[
    '-hide_banner',
    '-y',
    '-f',
    'image2',
    '-loop',
    '1',
    '-i',
    imagePath,
    '-i',
    audioPath,
    '-map',
    '0:v:0',
    '-map',
    '1:a:0',
    // BUG-2011：输出是 mp4，而 ffmpeg 默认等价 `-map_chapters 0` —— 一旦某个输入带
    // 章节，mp4 muxer 就会建一条与最后一个章节等长的 chapter text track，把
    // `mvhd.duration` 拉满（几秒的片段显示成整本的进度条）。
    //
    // 今天两路输入都不带章节（图片/帧序列 + 已由 extractAudioSegmentViaFfmpeg 裁好
    // 的裸 ADTS `.aac`），所以现在是安全的 —— 但那是个**隐式契约**，靠调用方永远传
    // 中间产物而不是原始 m4b/视频来维持。就地钉死，比指望远处的约定不被改动可靠；
    // 代价为零（没有章节可丢时这两个参数是空操作）。
    '-map_chapters',
    '-1',
    ..._clipVideoCodecArgs,
    '-r',
    '$fps',
    '-vf',
    filter,
    '-c:a',
    'aac',
    '-t',
    (durationMs / 1000).toStringAsFixed(3),
    outputPath,
  ];
}

/// BUG-809 / BUG-1322 / TODO-2357：**全平台统一 H.264**，无平台分支。
///
/// 历史（为什么这里曾经有分支）：旧桌面 ffmpeg-min 自 `e039cf760`（2026-07-07）已编入
/// `libx264`，而旧移动端自编 ffmpeg-kit 当时无外部 GPL 库，只能退到 libavcodec 原生
/// `mpeg4`（MPEG-4 Part 2）。但 mpeg4 的 Simple/Advanced Simple Profile 规格上限远低于
/// 本导出的 1080×1920 竖屏，libavcodec 既不 clamp 也不写正确的 profile/level，
/// 严格的硬件解码器有权拒绝——而 ffmpeg 仍 exit 0 产出文件，形成**静默产出打不开的
/// 文件**（与更早的 mjpeg 同型失败）。
///
/// TODO-2357 根治：移动端 ffmpeg-kit 重编时加 `--enable-gpl --enable-x264`（Fushi 自身
/// 即 GPL-3.0，与 x264 许可一致；`android.sh`/`ios.sh` 会写入 LICENSE.GPLv3），
/// 两端遂共用同一个 `libx264`。**特殊情况就此消失**：不再有 `h264` 开关、不再有按平台
/// 分叉的参数表、不再有"能编码但可能解不了"的规格盲区。
///
/// - `-preset veryfast` + `-crf 20`：高质量近视觉无损；文字/纯色底压缩率极高。
/// - `-pix_fmt yuv420p`：全平台硬解的最大兼容色度（且 H.264 High profile 基线要求）。
/// - `-movflags +faststart`：moov 前置，边下边播/接收端秒开。
///
/// 天花板守卫见 `audiobook_clip_synth_test.dart`：两端产物都必须含 libx264、
/// 且**不得**再出现 mpeg4。
const List<String> _clipVideoCodecArgs = <String>[
  '-c:v',
  'libx264',
  '-preset',
  'veryfast',
  '-crf',
  '20',
  '-pix_fmt',
  'yuv420p',
  '-movflags',
  '+faststart',
];

/// 纯函数：把 Flutter 离屏栅格化出的 **PNG** 字节（[renderAudiobookClipTextToPng]
/// / [renderAudiobookClipFrames] 唯一支持的输出格式）重编码成 **JPEG** 字节，供
/// [buildFfmpegImageAudioToVideoArgs]（单图）或 [buildFfmpegImageSeqAudioToVideoArgs]
/// （序列帧）的 image2 输入使用。
///
/// 根因（BUG-543）：移动端 ffmpeg-kit min 变体无 png decoder 但有 mjpeg decoder；
/// Flutter `Image.toByteData` 又只支持 png/rawRgba（不支持直出 jpeg），且移动/桌面
/// min 均无 rawvideo demuxer/decoder。故在 Dart 层用 `package:image` 把 png 解码后
/// 以 jpeg 重编码，得到两端 ffmpeg 都能解的静止帧。单图版与逐帧动态版（TODO-1115）
/// 共用此重编码，两条路径都只喂 JPEG，绝不触碰缺失的 png decoder。
///
/// [pngBytes] 解码失败（损坏/空）返回 null，调用方据此回退（记日志 + toast）。
/// [quality] 为 JPEG 质量（1-100），静态文本卡片用高质量避免文字边缘锯齿。
///
/// 解码 + 编码在原生内核（[encodeImageAsJpeg]，一帧约 70 ms，纯 Dart 时约 700 ms）。
Uint8List? encodeClipTextFrameAsJpg(Uint8List pngBytes, {int quality = 98}) =>
    encodeImageAsJpeg(pngBytes, quality: quality);

/// [encodeClipTextFrameAsJpg] 的后台 isolate 版本（TODO-1167 / BUG-552，安卓导出片段
/// 视频 ANR/OOM 根因修复）。
///
/// 根因：导出长片段时 `_synthDynamicClipVideo` 与静态回退在 **UI isolate** 同步逐帧调
/// [encodeClipTextFrameAsJpg]（2MP=1080×1920 PNG 解码 + JPEG 编码，每帧数十 ms），N 帧
/// 串起来同步无 await 冻死主线程 → 安卓 ANR 杀进程。这里把纯 Dart 的解码/编码整体卸到
/// 后台 isolate（[Isolate.run]）：传 [Uint8List]（PNG bytes）进、[Uint8List]（JPEG bytes）
/// 出，`package:image` 对象只在后台 isolate 内生灭（不能跨 isolate 传句柄），UI 线程不再
/// 被 2MP 解码/编码阻塞。解码失败返回 null，语义与同步版完全一致，调用方据此回退。
Future<Uint8List?> encodeClipTextFrameAsJpgAsync(
  Uint8List pngBytes, {
  int quality = 98,
}) {
  return runIsolateWithRoots<Uint8List?>(
    () => encodeClipTextFrameAsJpg(pngBytes, quality: quality),
  );
}

/// 纯函数：构建「逐帧 JPEG 序列 + 音频 → H.264 .mp4 短视频」的 ffmpeg 参数表（可单测）。
///
/// TODO-1115 动态高亮跟随：当时（旧）捆绑 ffmpeg-min **无 overlay/drawtext/concat/subtitles
/// filter**，所以逐句高亮靠 Flutter 侧逐帧渲 PNG，ffmpeg 只做「读序列帧 + 拼音频」
/// （统一 FFmpeg 已具备这些 filter，该设计作为既有实现保留）。
/// 用 image2 demuxer 读 `frame_%04d.jpg` 序列帧（[framePattern]，如 `frame_%04d.jpg`），
/// [framesDir] 是序列帧所在目录。
///
/// **为何 JPEG 而非 PNG（BUG-543，历史根因）**：旧移动端 ffmpeg-kit **min** 变体的
/// libavcodec **没有 png decoder**（只有 mjpeg/gif/bmp decoder），旧桌面 ffmpeg-min 同样
/// 无 png decoder（统一 FFmpeg 已具备）。Flutter 离屏只能直出 png，渲染层每帧 png 先经
/// [encodeClipTextFrameAsJpg] 重编码为 jpeg 落盘（`frame_%04d.jpg`），image2 序列帧
/// 走 mjpeg 解码（既有输出契约，历史原因保留）。
///
/// 关键参数与理由：
/// - `-framerate <fps> -i <framesDir>/<pattern>`：image2 demuxer 按 [fps] 读序列帧。
///   **不用** `-loop 1`（那是单张静态图）；序列帧本身携带时间轴。
/// - `-i audio`：完整音频输入。
/// - 编码器（TODO-2357）：**全平台 `libx264`**（见 [_clipVideoCodecArgs]）。
///   序列帧**输入**仍必须是 JPEG（BUG-543：两端都无 png
///   decoder，靠 mjpeg decoder 解 JPEG 输入——输入解码与输出编码是两回事）。
/// - `-c:a aac`：捆绑包唯一音频编码器。
/// - `-t [durationMs]`：输出时长 = 片段时长（帧计划与音频裁剪用的同一对毫秒值）。
///   不用 `-shortest`，理由同 [buildFfmpegImageAudioToVideoArgs]（FFmpeg 6.0 下序列帧
///   路径整条音频被吞，BUG-2940）。
/// - `-vf scale=...:pad=...`：缩放+黑边填充到精确偶数维度（yuv420p 要求偶数维度）。
///
/// **天花板守卫**：两端产物都必须走 libx264（TODO-2357 起移动端亦然，绝不得再出现
/// mpeg4/mjpeg 回退），且两路径绝不含 concat/overlay/drawtext
/// filter、序列帧输入必为 JPEG（非需 png decoder 的 .png）——由 audiobook_clip_synth_test
/// 断言。序列帧 JPEG 已由渲染层按每帧 highlightCueIndex 逐帧生成后经
/// [encodeClipTextFrameAsJpg] 重编码。
List<String> buildFfmpegImageSeqAudioToVideoArgs({
  required String framesDir,
  required String audioPath,
  required String outputPath,
  required int durationMs,
  String framePattern = 'frame_%04d.jpg',
  int width = 1080,
  int height = 1920,
  int fps = 12,
}) {
  final String filter =
      'scale=$width:$height:'
      'force_original_aspect_ratio=decrease,'
      'pad=$width:$height:(ow-iw)/2:(oh-ih)/2:color=black';
  // 用正斜杠拼输入模式：ffmpeg 在所有平台都接受 `/`；Windows 反斜杠会被 image2
  // demuxer 的 `%d` 解析规则误伤。
  final String inputPattern =
      framesDir.endsWith('/') || framesDir.endsWith('\\')
      ? '$framesDir$framePattern'
      : '$framesDir/$framePattern';
  return <String>[
    '-hide_banner',
    '-y',
    '-framerate',
    '$fps',
    '-i',
    inputPattern,
    '-i',
    audioPath,
    '-map',
    '0:v:0',
    '-map',
    '1:a:0',
    // BUG-2011：输出是 mp4，而 ffmpeg 默认等价 `-map_chapters 0` —— 一旦某个输入带
    // 章节，mp4 muxer 就会建一条与最后一个章节等长的 chapter text track，把
    // `mvhd.duration` 拉满（几秒的片段显示成整本的进度条）。
    //
    // 今天两路输入都不带章节（图片/帧序列 + 已由 extractAudioSegmentViaFfmpeg 裁好
    // 的裸 ADTS `.aac`），所以现在是安全的 —— 但那是个**隐式契约**，靠调用方永远传
    // 中间产物而不是原始 m4b/视频来维持。就地钉死，比指望远处的约定不被改动可靠；
    // 代价为零（没有章节可丢时这两个参数是空操作）。
    '-map_chapters',
    '-1',
    // TODO-2357：全平台 H.264（帧间压缩把逐句高亮的大量重复帧压到近零）。
    ..._clipVideoCodecArgs,
    '-vf',
    filter,
    '-c:a',
    'aac',
    '-t',
    (durationMs / 1000).toStringAsFixed(3),
    outputPath,
  ];
}

/// BUG-2940：退出码 0 + 文件非空不代表有声音——FFmpeg 6.0（移动端 ffmpeg-kit）在
/// 序列帧路径上曾把整条 ADTS 音频吞掉、照样退出 0。按这次 ffmpeg 自己的收尾统计行
/// 核对画面与声音两路都真的写进了数据；缺一路就删掉半成品、记日志、判失败。
AudiobookClipSynthResult? _rejectWithoutMuxedStreams(
  FfmpegRunResult result,
  File output,
  String logTag,
) {
  final String? missing = missingMuxedVideoAndAudio(result.output);
  if (missing == null) return null;
  _deleteClipSynthOutput(output);
  ErrorLogService.instance.log(logTag, '$missing; ${result.failureSummary}');
  return const AudiobookClipSynthResult.failure(
    AudiobookClipSynthFailure.outputMissing,
  );
}

/// 把 [imagePath]（文本图）+ [audioPath]（片段音频）合成成 [outputPath]
/// （H.264 .mp4 短视频）。返回成功/失败结果，绝不对调用方抛。
///
/// 镜像 [exportVideoClipViaFfmpeg]：有界超时、失败/超时清理半成品、ffmpeg 真因尾段
/// 写日志 + 回传 detail。[backend] 仅供测试注入，生产用 [resolveFfmpegBackend]。
Future<AudiobookClipSynthResult> synthAudiobookClipVideoViaFfmpeg({
  required String imagePath,
  required String audioPath,
  required String outputPath,
  required int durationMs,
  int width = 1080,
  int height = 1920,
  int fps = 12,
  FfmpegBackend? backend,
  Duration timeout = const Duration(minutes: 3),
}) async {
  final File output = File(outputPath);
  final bool imageMissing = !File(imagePath).existsSync();
  final bool audioMissing = !File(audioPath).existsSync();
  if (imageMissing || audioMissing) {
    _deleteClipSynthOutput(output);
    // BUG-2542：这条出口从前零日志，且不区分缺图还是缺音频。用户报「导出没用」
    // 时错误日志页一片空白，连是哪一步产物没落地都看不出来。
    ErrorLogService.instance.log(
      'AudiobookClipSynth',
      'input missing before ffmpeg: '
              '${imageMissing ? 'image=$imagePath ' : ''}'
              '${audioMissing ? 'audio=$audioPath' : ''}'
          .trim(),
    );
    return const AudiobookClipSynthResult.failure(
      AudiobookClipSynthFailure.inputMissing,
    );
  }

  try {
    output.parent.createSync(recursive: true);
    final FfmpegRunResult result = await (backend ?? resolveFfmpegBackend())
        .run(
          buildFfmpegImageAudioToVideoArgs(
            imagePath: imagePath,
            audioPath: audioPath,
            outputPath: outputPath,
            durationMs: durationMs,
            width: width,
            height: height,
            fps: fps,
          ),
          timeout,
        );
    if (result.isSuccess && output.existsSync() && output.lengthSync() > 0) {
      return _rejectWithoutMuxedStreams(result, output, 'AudiobookClipSynth') ??
          AudiobookClipSynthResult.success(outputPath);
    }
    _deleteClipSynthOutput(output);
    if (result.isSuccess) {
      // BUG-2542：ffmpeg 报退出码 0 却没留下产物——最需要证据的场景，从前偏偏
      // 一行不记（下面那条 log 只在 !isSuccess 时跑）。带上合并日志摘要。
      ErrorLogService.instance.log(
        'AudiobookClipSynth',
        'ffmpeg reported success but produced no output file at $outputPath; '
            '${result.failureSummary}',
      );
      return const AudiobookClipSynthResult.failure(
        AudiobookClipSynthFailure.outputMissing,
      );
    }
    ErrorLogService.instance.log('AudiobookClipSynth', result.failureSummary);
    final String reason = extractFfmpegFailureReason(result.output);
    return AudiobookClipSynthResult.failure(
      AudiobookClipSynthFailure.ffmpegFailed,
      detail: reason.isEmpty ? null : reason,
    );
  } on ProcessException catch (e, stack) {
    _deleteClipSynthOutput(output);
    ErrorLogService.instance.log(
      'AudiobookClipSynth',
      describeFfmpegProcessException(e),
      stack,
    );
    return AudiobookClipSynthResult.failure(
      AudiobookClipSynthFailure.ffmpegUnavailable,
      detail: e.message,
    );
  } catch (e, stack) {
    _deleteClipSynthOutput(output);
    ErrorLogService.instance.log('AudiobookClipSynth', e, stack);
    return AudiobookClipSynthResult.failure(
      AudiobookClipSynthFailure.ffmpegFailed,
      detail: e.toString(),
    );
  }
}

/// TODO-1115：把 [framesDir] 里的 JPEG 序列帧（`frame_%04d.jpg`，BUG-543）+ [audioPath] 完整音频
/// 合成成 [outputPath]（H.264 .mp4 逐句高亮跟随短视频）。镜像
/// [synthAudiobookClipVideoViaFfmpeg]：有界超时、失败/超时清理半成品、ffmpeg 真因写日志，
/// 绝不对调用方抛。序列帧由渲染层按帧计划落盘（[buildFfmpegImageSeqAudioToVideoArgs]）。
Future<AudiobookClipSynthResult> synthAudiobookClipFrameSeqVideoViaFfmpeg({
  required String framesDir,
  required String audioPath,
  required String outputPath,
  required int durationMs,
  String framePattern = 'frame_%04d.jpg',
  int width = 1080,
  int height = 1920,
  int fps = 12,
  FfmpegBackend? backend,
  Duration timeout = const Duration(minutes: 3),
}) async {
  final File output = File(outputPath);
  final bool framesMissing = !Directory(framesDir).existsSync();
  final bool audioMissing = !File(audioPath).existsSync();
  if (framesMissing || audioMissing) {
    _deleteClipSynthOutput(output);
    // 与 [synthAudiobookClipVideoViaFfmpeg] 同构去静默（BUG-2542）。
    ErrorLogService.instance.log(
      'AudiobookClipSeqSynth',
      'input missing before ffmpeg: '
              '${framesMissing ? 'framesDir=$framesDir ' : ''}'
              '${audioMissing ? 'audio=$audioPath' : ''}'
          .trim(),
    );
    return const AudiobookClipSynthResult.failure(
      AudiobookClipSynthFailure.inputMissing,
    );
  }

  try {
    output.parent.createSync(recursive: true);
    final FfmpegRunResult result = await (backend ?? resolveFfmpegBackend())
        .run(
          buildFfmpegImageSeqAudioToVideoArgs(
            framesDir: framesDir,
            audioPath: audioPath,
            outputPath: outputPath,
            durationMs: durationMs,
            framePattern: framePattern,
            width: width,
            height: height,
            fps: fps,
          ),
          timeout,
        );
    if (result.isSuccess && output.existsSync() && output.lengthSync() > 0) {
      return _rejectWithoutMuxedStreams(
            result,
            output,
            'AudiobookClipSeqSynth',
          ) ??
          AudiobookClipSynthResult.success(outputPath);
    }
    _deleteClipSynthOutput(output);
    if (result.isSuccess) {
      // 与 [synthAudiobookClipVideoViaFfmpeg] 同构去静默（BUG-2542）。
      ErrorLogService.instance.log(
        'AudiobookClipSeqSynth',
        'ffmpeg reported success but produced no output file at $outputPath; '
            '${result.failureSummary}',
      );
      return const AudiobookClipSynthResult.failure(
        AudiobookClipSynthFailure.outputMissing,
      );
    }
    ErrorLogService.instance.log(
      'AudiobookClipSeqSynth',
      result.failureSummary,
    );
    final String reason = extractFfmpegFailureReason(result.output);
    return AudiobookClipSynthResult.failure(
      AudiobookClipSynthFailure.ffmpegFailed,
      detail: reason.isEmpty ? null : reason,
    );
  } on ProcessException catch (e, stack) {
    _deleteClipSynthOutput(output);
    ErrorLogService.instance.log(
      'AudiobookClipSeqSynth',
      describeFfmpegProcessException(e),
      stack,
    );
    return AudiobookClipSynthResult.failure(
      AudiobookClipSynthFailure.ffmpegUnavailable,
      detail: e.message,
    );
  } catch (e, stack) {
    _deleteClipSynthOutput(output);
    ErrorLogService.instance.log('AudiobookClipSeqSynth', e, stack);
    return AudiobookClipSynthResult.failure(
      AudiobookClipSynthFailure.ffmpegFailed,
      detail: e.toString(),
    );
  }
}

void _deleteClipSynthOutput(File file) {
  try {
    if (file.existsSync()) file.deleteSync();
  } catch (_) {}
}
