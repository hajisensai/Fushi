/// 视频字幕管线的产物渲染（SRT 与套参考样式的 ASS）：管线导出与外部 AI 写回
/// （`subtitle_transcript_edit.dart`）共用，同一份 `final.json` 只有一种渲染结果。
library;

import 'package:fushi_asr_core/asr_core.dart' show AsrCueTokenTiming;
import 'package:fushi_asr_subtitles/asr_subtitles.dart'
    show SubtitleCue, SubtitleFormat, renderSubtitles, subtitleCueCharTimes;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_ass_style_transfer.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_draft.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_song_lyrics.dart'
    show isSubtitleLyricsCue;

/// 同基准：每条至少显示 0.3 s。
int _displayEndMs(SubtitleDraftCue c) =>
    c.endMs < c.startMs + 300 ? c.startMs + 300 : c.endMs;

/// 导出顺序：按开始时间升序（不改 [cues] 本身）。
List<SubtitleDraftCue> videoSubtitleExportOrder(List<SubtitleDraftCue> cues) =>
    List<SubtitleDraftCue>.of(cues)..sort(
      (SubtitleDraftCue a, SubtitleDraftCue b) =>
          a.startMs.compareTo(b.startMs),
    );

/// [cues]（已按 [videoSubtitleExportOrder] 排好）的 SRT。
String renderVideoSubtitleSrt(List<SubtitleDraftCue> cues) =>
    renderSubtitles(<SubtitleCue>[
      for (int i = 0; i < cues.length; i++)
        SubtitleCue(
          index: i + 1,
          startMs: cues[i].startMs,
          endMs: _displayEndMs(cues[i]),
          text: cues[i].text,
        ),
    ], SubtitleFormat.srt);

/// 按参考样式渲染 [cues]。
String renderVideoSubtitleStyledAss(
  List<SubtitleDraftCue> cues,
  AssStyleReference reference,
) => renderAssWithReferenceStyle(
  cues: <AssStyledCue>[
    for (final SubtitleDraftCue c in cues)
      AssStyledCue(
        startMs: c.startMs,
        endMs: _displayEndMs(c),
        text: c.text,
        // 逐字时间按 cue 的**原始**时长算（token 偏移相对原起点）；上面的
        // 300 ms 下限只拉长显示，扫光唱完后停在全亮。
        charTimes: _cueCharTimes(c),
        lyricsHint: isSubtitleLyricsCue(c) || _lyricsMark.hasMatch(c.text),
      ),
  ],
  reference: reference,
);

final RegExp _lyricsMark = RegExp(r'^[\s　]*[♪♫♬]');

/// 草稿行的逐字时间（来自日语音频的 ASR 逐 token 时间）；没有 token 时间、或校对
/// 后的文字与识别原文对不上（歌词被整段替换等）时为 null。
List<AssCharTime>? _cueCharTimes(SubtitleDraftCue c) {
  final AsrCueTokenTiming? timing = c.tokenTiming;
  if (timing == null || c.endMs <= c.startMs) return null;
  return subtitleCueCharTimes(
    timing,
    SubtitleCue(index: 1, startMs: c.startMs, endMs: c.endMs, text: c.text),
  );
}
