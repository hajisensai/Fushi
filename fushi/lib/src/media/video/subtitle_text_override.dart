/// 视频字幕覆盖层（反馈 gleDreKAvo / dpAsMkUjKT 改文本，N1s4veFrjT 改终点）：用户在
/// 字幕列表 / 字幕工作台里手改单条字幕后，改动按「视频 + 字幕源」存进 Drift 表
/// `video_subtitle_text_overrides`，字幕每次装进播放器（换源 / 重载 / libmpv 回流）都按
/// `(startMs, 原文)` 重新套一遍。
///
/// 一句能改三样：文本、起点、终点（字幕工作台打轴）。命中键始终是**字幕源里的**起点，
/// 改起点不换键，但会改列表顺序（[applySubtitleCueOverrides]）。只换 cue 的副本，不碰字幕文件 / 内封轨 / 在线轨本身；
/// 改后副本把原 cue 挂在 [AudioCue.uneditedCue] 上，还原 = 换回原 cue（样式 markup、
/// 原起止原样回来）。
library;

import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/media/video/player_decoded_subtitle_cues.dart';

export 'package:fushi_engine/media/video/subtitle_text_override_keys.dart';

/// 一层手改字幕的存储键（视频 + 字幕源）。
typedef SubtitleOverrideKeys = ({String videoKey, String sourceKey});

/// 装进播放器的一份主字幕：这份里的每一句都属于同一层覆盖（同一对
/// [SubtitleOverrideKeys]）。句子从播放器换下去之后归属仍在（[of]），所以迟到的改动——换源
/// 前没提交的文字、排着队的打点——照样写回它原来的字幕源名下。
///
/// 播放器只管「哪些句子是一份」（换源开一份新的，补全 / 回流的句子加进当前这份）；键由
/// 页面在写字幕源指针时 [bind]：指针常在 cue 换上之后才写，所以同一程里后写的算数。
class SubtitleCueLayer {
  static final Expando<SubtitleCueLayer> _layerOf = Expando<SubtitleCueLayer>(
    'subtitle-cue-layer',
  );

  /// [cue]（改后副本或原 cue）所属的那一份；没装进过播放器为 null。
  static SubtitleCueLayer? of(AudioCue cue) => _layerOf[cue.uneditedCue ?? cue];

  /// 这一份的存储键；还没绑过为 null。
  SubtitleOverrideKeys? get keys => _keys;
  SubtitleOverrideKeys? _keys;
  Object? _session;

  /// 绑上存储键。[session] 是播放器的哪一程（换集 / 重载算新的一程）：换集时新一集的指针
  /// 先写、旧字幕还没换下去，不能把旧字幕改挂到新一集名下。
  void bind(SubtitleOverrideKeys keys, {required Object session}) {
    if (_session != null && !identical(_session, session)) return;
    _session = session;
    _keys = keys;
  }

  void adopt(Iterable<AudioCue> cues) {
    for (final AudioCue cue in cues) {
      _layerOf[cue.uneditedCue ?? cue] = this;
    }
  }
}

/// 一句字幕的手改：改后文本、改后起点、改后终点，各自可缺（null = 这一样没改）。
class SubtitleCueOverride {
  const SubtitleCueOverride({this.text, this.startMs, this.endMs});

  /// [cue]（改后副本或原 cue）此刻带着的手改；都没改时返回 null。
  static SubtitleCueOverride? of(AudioCue cue) => SubtitleCueOverride.resolved(
    source: cue.uneditedCue ?? cue,
    text: cue.text,
    startMs: cue.startMs,
    endMs: cue.endMs,
  );

  /// 把「想要的文本 / 起点 / 终点」对着原 cue [source] 化简：与原 cue 相同的那一样记
  /// null，全都相同返回 null（= 没有手改，对应的行该删掉）。[startMs] 不给 = 起点不改；
  /// 起点不早于终点（这句没有时长）时起点的手改不算。
  static SubtitleCueOverride? resolved({
    required AudioCue source,
    required String text,
    required int endMs,
    int? startMs,
  }) {
    final String? editedText = text == source.text ? null : text;
    final int? editedStartMs =
        startMs != null &&
            startMs >= 0 &&
            startMs != source.startMs &&
            startMs < endMs
        ? startMs
        : null;
    final int? editedEndMs =
        endMs != source.endMs && endMs > (editedStartMs ?? source.startMs)
        ? endMs
        : null;
    if (editedText == null && editedStartMs == null && editedEndMs == null) {
      return null;
    }
    return SubtitleCueOverride(
      text: editedText,
      startMs: editedStartMs,
      endMs: editedEndMs,
    );
  }

  /// 改后文本；null = 文本没改。
  final String? text;

  /// 改后起点（字幕时间轴毫秒）；null = 起点没改。
  final int? startMs;

  /// 改后终点（字幕时间轴毫秒）；null = 终点没改。
  final int? endMs;

  @override
  bool operator ==(Object other) =>
      other is SubtitleCueOverride &&
      other.text == text &&
      other.startMs == startMs &&
      other.endMs == endMs;

  @override
  int get hashCode => Object.hash(text, startMs, endMs);

  @override
  String toString() =>
      'SubtitleCueOverride(text: $text, startMs: $startMs, endMs: $endMs)';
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

  /// 由数据库行构造。只改了时间的行文本列存的是原文（见表文档）。
  factory SubtitleCueOverrides.fromRows(
    Iterable<VideoSubtitleTextOverrideRow> rows,
  ) => SubtitleCueOverrides(<(int, String), SubtitleCueOverride>{
    for (final VideoSubtitleTextOverrideRow row in rows)
      (row.startMs, row.originalText): SubtitleCueOverride(
        text: row.editedText == row.originalText ? null : row.editedText,
        startMs: row.editedStartMs,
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
    startMs: hit.startMs,
    endMs: hit.endMs ?? unedited.endMs,
  );
  if (wanted == null) return unedited;
  if (!identical(unedited, cue) && SubtitleCueOverride.of(cue) == wanted) {
    return cue;
  }
  return _editedCopy(unedited, wanted);
}

/// 把 [overrides] 套到整份 cue 列表上；一条都没变时返回 [cues] 本身（调用方据此
/// 判断要不要通知重绘）。改后起点越过邻句时按新起点重排，
/// 下标随之变化——同一句按 `uneditedCue ?? cue` 的身份认。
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
  if (out == null) return cues;
  // 播放器按起点升序找当前句：改过起点的可能越过邻句，重排（稳定，同起点保持原序）。
  for (int i = 1; i < out.length; i++) {
    if (out[i].startMs < out[i - 1].startMs) return _sortedByStart(out);
  }
  return out;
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

List<AudioCue> _sortedByStart(List<AudioCue> cues) {
  final List<int> order = List<int>.generate(cues.length, (int i) => i)
    ..sort((int a, int b) {
      final int byStart = cues[a].startMs.compareTo(cues[b].startMs);
      return byStart != 0 ? byStart : a.compareTo(b);
    });
  return <AudioCue>[for (final int i in order) cues[i]];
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
    ..startMs = edit.startMs ?? unedited.startMs
    ..endMs = edit.endMs ?? unedited.endMs
    ..audioFileIndex = unedited.audioFileIndex
    // 文本没改：行内样式与逐 token 时间都还成立，原样沿用。
    ..markup = text == null
        ? unedited.markup
        : _markupForEditedText(unedited.markup, text)
    // 逐 token 时间是原文 token 的，对改后文本不成立。
    // 起点改了，相对原起点的偏移同样不成立。
    ..tokenTiming = text == null && edit.startMs == null
        ? unedited.tokenTiming
        : null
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
