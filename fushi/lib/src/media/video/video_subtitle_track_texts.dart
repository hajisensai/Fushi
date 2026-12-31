import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart'
    show joinMinedSentences;
import 'package:fushi/src/media/video/video_simultaneous_cues.dart'
    show joinSimultaneousCueText, simultaneousCueGroup;
import 'package:fushi_anki/fushi_anki_core.dart'
    show SubtitleCueTiming, SubtitleTrackTexts;
import 'package:fushi_audio/fushi_audio.dart' show AudioCue, foldSignRuns;

// 「制卡句时间窗内某条字幕流的原文」的唯一取法（反馈 di6Ket2Np7：主字幕、副字幕分别映射到
// Anki 字段，渲染 `{primary-subtitle}` / `{secondary-subtitle}`）。
//
// 时间窗是制卡句**未加首尾留白**的区间，换到播放器轴（主副两条流可以各自调轴，只有在播放器
// 轴上它们才可比）。一条 cue 算进来要同时满足：
// - 与窗的重叠为正；
// - 重叠至少占「cue 时长与窗长中较短者」的一半——双语字幕两条轨的断句常错开几百毫秒，
//   只擦到窗边的前一句 / 后一句不算这一句的译文；一条长 cue 覆盖了整句（或一句被拆成几条
//   短 cue）都照样算进来；
// - 有可读正文（图形字幕时间表、`\p` 绘图事件没有正文）。
// 选中的 cue 按流内顺序，同时显示的多行按 [simultaneousCueGroup] 合成一句（与制卡句
// 「同时出现的多行字幕 = 一句」同一判据），句与句之间按 [joinMinedSentences] 以换行连接。

/// [cues]（一条字幕流，字幕文件坐标）在播放器轴窗 `[windowStartMs, windowEndMs)` 内的原文。
/// [delayMs] 是这条流的生效调轴（播放器轴 = 字幕坐标 + delayMs）。窗非正、流为空或没有
/// 符合条件的 cue 时回 null。
String? subtitleStreamTextInWindow({
  required List<AudioCue> cues,
  required int delayMs,
  required int windowStartMs,
  required int windowEndMs,
}) {
  final int windowMs = windowEndMs - windowStartMs;
  if (windowMs <= 0 || cues.isEmpty) return null;
  final List<AudioCue> shown = foldSignRuns(cues);
  final List<AudioCue> picked = <AudioCue>[
    for (final AudioCue cue in shown)
      if (_overlapsEnough(cue, delayMs, windowStartMs, windowEndMs)) cue,
  ];
  if (picked.isEmpty) return null;
  final Set<AudioCue> consumed = Set<AudioCue>.identity();
  final List<String> sentences = <String>[];
  for (final AudioCue cue in picked) {
    if (consumed.contains(cue)) continue;
    final List<AudioCue> group = <AudioCue>[
      for (final AudioCue member in simultaneousCueGroup(shown, cue))
        if (picked.any((AudioCue p) => identical(p, member))) member,
    ];
    consumed.addAll(group);
    sentences.add(joinSimultaneousCueText(group));
  }
  final String text = joinMinedSentences(sentences);
  return text.isEmpty ? null : text;
}

/// 逐句时间（[SubtitleTrackTexts.cues]）比制卡句窗前后各多取的一段。取字幕时最终片段区间还没定
/// （首尾留白、「高级制卡」把起止往外挪），多取的部分由制卡引擎按最终区间裁掉。
const int kSubtitleCueTimingMarginMs = 60000;

/// [cues]（一条字幕流，字幕文件坐标）在播放器轴窗附近（前后各 [kSubtitleCueTimingMarginMs]）每一句
/// 的起止，换到播放器轴。没有正文的 cue 不算；窗非正回空表。
List<SubtitleCueTiming> subtitleCueTimingsAround({
  required List<AudioCue> cues,
  required int delayMs,
  required int windowStartMs,
  required int windowEndMs,
}) {
  if (windowEndMs <= windowStartMs) return const <SubtitleCueTiming>[];
  final int from = windowStartMs - kSubtitleCueTimingMarginMs;
  final int to = windowEndMs + kSubtitleCueTimingMarginMs;
  return <SubtitleCueTiming>[
    for (final AudioCue cue in foldSignRuns(cues))
      if (!cue.isRenderOnly &&
          cue.text.trim().isNotEmpty &&
          cue.shownEndMs > cue.shownStartMs &&
          cue.shownStartMs + delayMs < to &&
          cue.shownEndMs + delayMs > from)
        SubtitleCueTiming(
          text: cue.text.trim(),
          startMs: cue.shownStartMs + delayMs,
          endMs: cue.shownEndMs + delayMs,
        ),
  ];
}

/// 主 / 副两条字幕流在同一个播放器轴窗内的原文，外加附近的逐句时间（取主字幕流，它附近没有字幕
/// 才取副字幕流）；什么都没有时回 null。
SubtitleTrackTexts? subtitleTrackTextsInWindow({
  required List<AudioCue> primaryCues,
  required int primaryDelayMs,
  required List<AudioCue> secondaryCues,
  required int secondaryDelayMs,
  required int windowStartMs,
  required int windowEndMs,
}) {
  final List<SubtitleCueTiming> primaryTimings = subtitleCueTimingsAround(
    cues: primaryCues,
    delayMs: primaryDelayMs,
    windowStartMs: windowStartMs,
    windowEndMs: windowEndMs,
  );
  final SubtitleTrackTexts texts = SubtitleTrackTexts(
    cues: primaryTimings.isNotEmpty
        ? primaryTimings
        : subtitleCueTimingsAround(
            cues: secondaryCues,
            delayMs: secondaryDelayMs,
            windowStartMs: windowStartMs,
            windowEndMs: windowEndMs,
          ),
    primary: subtitleStreamTextInWindow(
      cues: primaryCues,
      delayMs: primaryDelayMs,
      windowStartMs: windowStartMs,
      windowEndMs: windowEndMs,
    ),
    secondary: subtitleStreamTextInWindow(
      cues: secondaryCues,
      delayMs: secondaryDelayMs,
      windowStartMs: windowStartMs,
      windowEndMs: windowEndMs,
    ),
  );
  return texts.isEmpty ? null : texts;
}

bool _overlapsEnough(
  AudioCue cue,
  int delayMs,
  int windowStartMs,
  int windowEndMs,
) {
  if (cue.isRenderOnly || cue.text.trim().isEmpty) return false;
  final int startMs = cue.shownStartMs + delayMs;
  final int endMs = cue.shownEndMs + delayMs;
  final int overlapMs =
      (endMs < windowEndMs ? endMs : windowEndMs) -
      (startMs > windowStartMs ? startMs : windowStartMs);
  if (overlapMs <= 0) return false;
  final int cueMs = endMs - startMs;
  final int windowMs = windowEndMs - windowStartMs;
  final int shorterMs = cueMs < windowMs ? cueMs : windowMs;
  return overlapMs * 2 >= shorterMs;
}
