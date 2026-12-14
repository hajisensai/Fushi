/// 视频字幕覆盖层（反馈 gleDreKAvo / dpAsMkUjKT 改文本，N1s4veFrjT 改终点）：用户在
/// 字幕列表 / 字幕工作台里手改单条字幕后，改动按「视频 + 字幕源」存进 Drift 表
/// `video_subtitle_text_overrides`，字幕每次装进播放器（换源 / 重载 / libmpv 回流）都按
/// `(startMs, 原文)` 重新套一遍。
///
/// 一句能改两样：文本、终点（「话还没说完字幕就结束了」时把终点拖到播放头）。起点是
/// 命中键与排序键，不在这一层改。只换 cue 的副本，不碰字幕文件 / 内封轨 / 在线轨本身；
/// 改后副本把原 cue 挂在 [AudioCue.uneditedCue] 上，还原 = 换回原 cue（样式 markup、
/// 原终点原样回来）。
library;

import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/media/video/player_decoded_subtitle_cues.dart';

export 'package:fushi_engine/media/video/subtitle_text_override_keys.dart';

/// 一句字幕的手改：改后文本、改后终点，各自可缺（null = 这一样没改）。
class SubtitleCueOverride {
  const SubtitleCueOverride({this.text, this.endMs});

  /// [cue]（改后副本或原 cue）此刻带着的手改；两样都没改时返回 null。
  static SubtitleCueOverride? of(AudioCue cue) => SubtitleCueOverride.resolved(
    source: cue.uneditedCue ?? cue,
    text: cue.text,
    endMs: cue.endMs,
  );

  /// 把「想要的文本 / 终点」对着原 cue [source] 化简：与原 cue 相同的那一样记 null，
  /// 两样都相同返回 null（= 没有手改，对应的行该删掉）。
  static SubtitleCueOverride? resolved({
    required AudioCue source,
    required String text,
    required int endMs,
  }) {
    final String? editedText = text == source.text ? null : text;
    final int? editedEndMs = isValidEditedEndMs(source, endMs) ? endMs : null;
    if (editedText == null && editedEndMs == null) return null;
    return SubtitleCueOverride(text: editedText, endMs: editedEndMs);
  }

  /// [endMs] 能不能当 [source] 的改后终点：必须晚于起点（否则这句没有时长），且与
  /// 原终点不同（相同 = 没改）。
  static bool isValidEditedEndMs(AudioCue source, int endMs) =>
      endMs > source.startMs && endMs != source.endMs;

  /// 改后文本；null = 文本没改。
  final String? text;

  /// 改后终点（字幕时间轴毫秒）；null = 终点没改。
  final int? endMs;

  @override
  bool operator ==(Object other) =>
      other is SubtitleCueOverride &&
      other.text == text &&
      other.endMs == endMs;

  @override
  int get hashCode => Object.hash(text, endMs);

  @override
  String toString() => 'SubtitleCueOverride(text: $text, endMs: $endMs)';
}

/// 一个「视频 + 字幕源」下的全部手改：`(startMs, 原文) → 手改`。
class SubtitleCueOverrides {
  const SubtitleCueOverrides._(this._edited);

  /// [edited] 的键是 `(startMs, 原文)`。
  factory SubtitleCueOverrides(
    Map<(int, String), SubtitleCueOverride> edited,
  ) => edited.isEmpty
      ? empty
      : SubtitleCueOverrides._(
          Map<(int, String), SubtitleCueOverride>.unmodifiable(edited),
        );

  /// 由数据库行构造。只改了终点的行文本列存的是原文（见表文档）。
  factory SubtitleCueOverrides.fromRows(
    Iterable<VideoSubtitleTextOverrideRow> rows,
  ) => SubtitleCueOverrides(<(int, String), SubtitleCueOverride>{
    for (final VideoSubtitleTextOverrideRow row in rows)
      (row.startMs, row.originalText): SubtitleCueOverride(
        text: row.editedText == row.originalText ? null : row.editedText,
        endMs: row.editedEndMs,
      ),
  });

  static const SubtitleCueOverrides empty = SubtitleCueOverrides._(
    <(int, String), SubtitleCueOverride>{},
  );

  final Map<(int, String), SubtitleCueOverride> _edited;

  bool get isEmpty => _edited.isEmpty;
  int get length => _edited.length;

  /// 命中的手改；没改过返回 null。
  SubtitleCueOverride? overrideFor(int startMs, String originalText) =>
      _edited[(startMs, originalText)];
}

/// 把 [overrides] 套到一条 cue 上。幂等：已是改后副本的 cue 按它的原 cue 重新判定，
/// 覆盖被删（还原）时换回原 cue。没有任何变化时返回 [cue] 本身。
AudioCue applySubtitleCueOverride(
  AudioCue cue,
  SubtitleCueOverrides overrides,
) {
  final AudioCue unedited = cue.uneditedCue ?? cue;
  final SubtitleCueOverride? hit = overrides.overrideFor(
    unedited.startMs,
    unedited.text,
  );
  if (hit == null) return unedited;
  // 库里的行可能对不上现在这条 cue（终点不晚于起点、或与原值相同）：按原 cue 化简。
  final SubtitleCueOverride? wanted = SubtitleCueOverride.resolved(
    source: unedited,
    text: hit.text ?? unedited.text,
    endMs: hit.endMs ?? unedited.endMs,
  );
  if (wanted == null) return unedited;
  if (!identical(unedited, cue) && SubtitleCueOverride.of(cue) == wanted) {
    return cue;
  }
  return _editedCopy(unedited, wanted);
}

/// 把 [overrides] 套到整份 cue 列表上；一条都没变时返回 [cues] 本身（调用方据此
/// 判断要不要通知重绘）。不动起点，列表顺序与下标不变。
List<AudioCue> applySubtitleCueOverrides(
  List<AudioCue> cues,
  SubtitleCueOverrides overrides,
) {
  List<AudioCue>? out;
  for (int i = 0; i < cues.length; i++) {
    final AudioCue next = applySubtitleCueOverride(cues[i], overrides);
    if (identical(next, cues[i])) continue;
    out ??= List<AudioCue>.of(cues);
    out[i] = next;
  }
  return out ?? cues;
}

/// libmpv 回流的暂定时长句（mpv 没给 `sub-end`）按真实位置 [atMs] 收尾
/// （[closePlayerDecodedCue] 的口径）。[cue] 是列表里那一条，可能是手改副本：收尾收的是
/// **字幕源的终点**，所以落在原 cue 上；副本的终点没被用户改过时跟着走，改过的保持用户值。
/// 返回列表里这一条的终点是否变了。
bool closeProvisionalCueEnd(AudioCue cue, int atMs) {
  final AudioCue source = cue.uneditedCue ?? cue;
  if (identical(source, cue)) return closePlayerDecodedCue(cue, atMs);
  final bool endEdited = cue.isEndEdited;
  if (!closePlayerDecodedCue(source, atMs) || endEdited) return false;
  cue.endMs = source.endMs;
  return true;
}

AudioCue _editedCopy(AudioCue unedited, SubtitleCueOverride edit) {
  final String? text = edit.text;
  final AudioCue copy = AudioCue()
    ..id = unedited.id
    ..bookKey = unedited.bookKey
    ..chapterHref = unedited.chapterHref
    ..sentenceIndex = unedited.sentenceIndex
    ..textFragmentId = unedited.textFragmentId
    ..text = text ?? unedited.text
    ..startMs = unedited.startMs
    ..endMs = edit.endMs ?? unedited.endMs
    ..audioFileIndex = unedited.audioFileIndex
    // 文本没改：行内样式与逐 token 时间都还成立，原样沿用。
    ..markup = text == null
        ? unedited.markup
        : _markupForEditedText(unedited.markup, text)
    // 逐 token 时间是原文 token 的，对改后文本不成立。
    ..tokenTiming = text == null ? unedited.tokenTiming : null
    ..uneditedCue = unedited;
  return copy;
}

/// 改后文本的 markup：保留整句几何与 cue 级样式（位置 / 锚点 / ASS Style / 淡入淡出
/// / 旋转 / 缩放 / 运动 / 层 / 裁剪），丢掉按原文 grapheme 下标定位的行内样式区间、
/// 硬换行下标与矢量绘图——下标对改后文本不再成立。
SubtitleMarkup? _markupForEditedText(SubtitleMarkup? markup, String edited) {
  if (markup == null) return null;
  return SubtitleMarkup(
    plainText: edited,
    spans: const <SubtitleSpan>[],
    anchor: markup.anchor,
    posFraction: markup.posFraction,
    cueStyle: markup.cueStyle,
    playResY: markup.playResY,
    playResX: markup.playResX,
    fade: markup.fade,
    rotationDeg: markup.rotationDeg,
    scale: markup.scale,
    move: markup.move,
    layer: markup.layer,
    clip: markup.clip,
    transitions: markup.transitions,
    rotationXDeg: markup.rotationXDeg,
    rotationYDeg: markup.rotationYDeg,
    shearX: markup.shearX,
    shearY: markup.shearY,
    // 改的是字，不是排版：特效字幕手改后仍是特效（H7r4mf_z2n 的列表开关照旧作用）。
    isEffect: markup.isEffect,
  );
}
