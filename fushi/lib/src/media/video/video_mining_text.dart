import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart';
import 'package:fushi/src/media/video/video_simultaneous_cues.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudioCue;

/// 最近一次查词的那段文字是从哪里点的。
///
/// 查词同时记下两样东西：被查的**文字**（写进卡片的句子）与**锚点字幕**（裁音频 / 截画面的
/// 时间窗）。在字幕上查词时两者是同一句；在聊天回放里查词时锚点只是「那一刻正在放的字幕」，
/// 与被查的文字无关。BUG-6490：此前没有这份来源，制卡处只能猜，把锚点字幕写成了句子。
enum VideoLookupTextOrigin {
  /// 字幕（画面字幕 / 字幕列表 / 画面 OCR 猜出的锚点）：文字就是锚点那一句。
  subtitle,

  /// 聊天回放：文字是那条聊天，锚点字幕只给音画时间窗。
  chat,
}

/// 视频制卡写进卡片的两段文字（`{sentence}` 与 `{cue-sentence}`）的**唯一**取法：本机播放器、
/// 网页档的 YouTube 直裁 / 入队 / 只写字段、网页播放器页都从这里取。
///
/// * [draft] 里有「上 N 句 / 下 N 句」：两者都是合并文本。
/// * [VideoLookupTextOrigin.chat]：两者都是被查的那条聊天。
/// * [VideoLookupTextOrigin.subtitle]：句子是被查的字幕（没查过词就制卡时取锚点那句），
///   `cueSentence` 是锚点 [cue] 所在整句（同时显示的多行合一，反馈 rLCxUJ-2i4）。
///
/// [cueStream] 是 [cue] 所属的那条字幕流。
({String sentence, String? cueSentence}) resolveVideoMiningText({
  required String lookupSentence,
  required VideoLookupTextOrigin origin,
  required AudioCue? cue,
  required List<AudioCue> cueStream,
  required MiningSentenceDraft draft,
}) {
  final String composed = draft.composeText(lookupSentence);
  if (!draft.isEmpty) return (sentence: composed, cueSentence: composed);
  switch (origin) {
    case VideoLookupTextOrigin.chat:
      return (sentence: composed, cueSentence: composed);
    case VideoLookupTextOrigin.subtitle:
      final String? cueText = cue == null
          ? null
          : simultaneousCueText(cueStream, cue);
      return (
        sentence: composed.isEmpty ? (cueText ?? '') : composed,
        cueSentence: cueText,
      );
  }
}

/// 把取好的句子放进制卡字段：字段里已有非空句子（手机遥控带来的）时原样返回。
Map<String, String> withVideoMiningSentence(
  Map<String, String> fields,
  String sentence,
) => (fields['sentence'] ?? '').trim().isNotEmpty || sentence.isEmpty
    ? fields
    : <String, String>{...fields, 'sentence': sentence};
