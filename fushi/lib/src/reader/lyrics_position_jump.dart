import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_compute/fushi_compute.dart' show StudyOffset, StudySpan;

/// 把 cue 的 `fushi-cue://` 片段（**可匹配坐标**）换算成章内**学习单位**区间；换算不出
/// 返回 null。阅读器侧的实现是 `_studyRangeForAudioFragment`（经本章 `ChapterTextMap`；
/// 开书恢复 / 目录锚点 / `cueStudyOffset` 同一条换算）。
typedef CueStudyRangeOf = StudySpan? Function(SubtitleRematchFragment fragment);

/// 歌词模式「进度跳转」：在 [cues] 里找离章内**学习单位**偏移 [studyOffset] 最近的
/// 句子 cue——覆盖它的那句；落在两句之间（标题 / 插图等没对齐的字）取其后第一句，
/// 章尾之后取最后一句。只认 `fushi-cue://` 家族（[SubtitleRematchCodec]），且只认
/// `sectionIndex == section` 的 cue；没有可比的 cue 返回 null。
///
/// [studyOffset] 来自阅读进度字数（学习单位），而片段里的 `normCharStart/End` 是可匹配
/// 坐标：两者在章内有标点 / 空白 / ruby / 插图时逐渐偏离，越往章尾错得越多。所以每句先经
/// [studyRangeOf] 换成学习区间再比；换算不出的 cue 不参与比较——拿可匹配区间顶替就是
/// 跨口径比较（BUG-2333 那一类），类型上也写不出来。
/// 书签 / 收藏传 [requireCoverage]，只接受真正包含落点的句子，不吸附到邻句。
AudioCue? audioCueNearStudyOffset(
  Iterable<AudioCue> cues, {
  required int section,
  required StudyOffset studyOffset,
  required CueStudyRangeOf studyRangeOf,
  bool requireCoverage = false,
}) {
  AudioCue? after;
  StudyOffset afterStart = const StudyOffset(0);
  AudioCue? before;
  StudyOffset beforeEnd = const StudyOffset(0);
  for (final AudioCue cue in cues) {
    final SubtitleRematchFragment? frag = SubtitleRematchCodec.tryDecode(
      cue.textFragmentId,
    );
    if (frag == null || frag.sectionIndex != section) continue;
    final StudySpan? study = studyRangeOf(frag);
    if (study == null || study.length <= 0) continue;
    final StudyOffset start = study.offset;
    final StudyOffset end = study.offset + study.length;
    if (start <= studyOffset && end > studyOffset) return cue;
    if (requireCoverage) continue;
    if (start > studyOffset && (after == null || start < afterStart)) {
      after = cue;
      afterStart = start;
    }
    if (end <= studyOffset && (before == null || end > beforeEnd)) {
      before = cue;
      beforeEnd = end;
    }
  }
  return after ?? before;
}
