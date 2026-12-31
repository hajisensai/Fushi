import 'package:fushi_audio/src/audiobook/audiobook_model.dart';
import 'package:fushi_audio/src/parsers/subtitle_markup.dart';

/// [a] 与 [b] 是不是同一条字幕：同一个对象，或同一段逐帧招牌字的两帧。
bool isSameShownCue(AudioCue a, AudioCue b) {
  if (identical(a, b)) return true;
  final SubtitleSignRun? run = a.signRun;
  return run != null && run.head == b.signRun?.head;
}

/// [cues]（一条字幕流，按起点升序）里每段逐帧招牌字只留第一帧（es5nO0TAgR）。
///
/// 给按**文字**用字幕的地方（制卡上下文、字幕原文字段、副屏列表）：几十上百帧在文字上
/// 是同一条，留下的那帧的时间读 [AudioCue.shownStartMs] / [AudioCue.shownEndMs]。画面渲染
/// 要逐帧画，不走这里。没有招牌字时原样返回。
List<AudioCue> foldSignRuns(List<AudioCue> cues) {
  if (!cues.any((AudioCue cue) => cue.signRun != null)) return cues;
  final Set<int> seen = <int>{};
  return <AudioCue>[
    for (final AudioCue cue in cues)
      if (switch (cue.signRun) {
        null => true,
        SubtitleSignRun(:final int head) => seen.add(head),
      })
        cue,
  ];
}
