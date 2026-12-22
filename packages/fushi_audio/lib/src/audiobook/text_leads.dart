/// 「文字领读」（音频播到当前屏末句句末就停、翻屏续播）的纯几何与决策：屏范围、
/// 位置与屏的关系、换屏后音频怎么跟。播放协调状态机
/// （[AudiobookPlaybackCoordinator]）的文字领读区域用它；reader 侧的偏好值与 VN
/// 引擎回传解析留在 app 的 `text_leads_page_stop.dart`。
library;

import 'audiobook_model.dart';

/// 判断「音频是否已在这一屏」时，屏首句起点前放宽的毫秒数：上一屏末句的句末与
/// 本屏首句的句首之间常有几十到一两百毫秒的静音，停在上一屏句末的位置要算作已在
/// 本屏开头（原地续播），而不是再 seek 一次。
const int kTextLeadsPageStartToleranceMs = 250;

/// 当前屏上的有声书句子范围：[first] = 第一句（屏首续播 / 跳转的落点），[last] =
/// 最后一句（播到它的句末就停）。两者都按「句首落在本屏」取，跨屏的长句归它开头
/// 所在的那一屏。
class TextLeadsPageBounds {
  const TextLeadsPageBounds({required this.first, required this.last});

  final AudioCue first;
  final AudioCue last;

  /// 同一屏重复上报（重排 / 换样式 / 同屏重建）时判等用，按句子身份而非对象引用
  /// （章节重载会换一份新对象的 cue 列表）。
  bool sameRangeAs(TextLeadsPageBounds? other) =>
      other != null &&
      sameTextLeadsCue(first, other.first) &&
      sameTextLeadsCue(last, other.last);
}

bool sameTextLeadsCue(AudioCue a, AudioCue b) =>
    a.audioFileIndex == b.audioFileIndex &&
    a.startMs == b.startMs &&
    a.endMs == b.endMs &&
    a.textFragmentId == b.textFragmentId;

/// 文字领读此刻是否生效：reader 条件成立、跟随音频开着、且不在歌词模式（歌词模式
/// 期间正文面脱开、停着不跟随音频）。
bool textLeadsActive({
  required bool requested,
  required bool followAudio,
  required bool lyricsOverlay,
}) => requested && followAudio && !lyricsOverlay;

/// 播放位置按「文件下标 → 文件内毫秒」排序比较。
int comparePlaybackPosition({
  required int fileA,
  required int msA,
  required int fileB,
  required int msB,
}) {
  if (fileA != fileB) return fileA.compareTo(fileB);
  return msA.compareTo(msB);
}

/// 位置（已扣掉音画延迟的 [effectiveMs]）是否已到 / 越过本屏末句的句末。
bool textLeadsPastPageEnd({
  required int fileIndex,
  required int effectiveMs,
  required AudioCue last,
}) =>
    comparePlaybackPosition(
      fileA: fileIndex,
      msA: effectiveMs,
      fileB: last.audioFileIndex,
      msB: last.endMs,
    ) >=
    0;

/// 音频位置是否落在这一屏：不早于首句句首（含 [kTextLeadsPageStartToleranceMs]
/// 余量）且还没播完末句。停在上一屏末句句末的位置因此算作「在下一屏开头」。
bool textLeadsAudioOnPage({
  required int fileIndex,
  required int effectiveMs,
  required TextLeadsPageBounds bounds,
}) {
  final bool afterStart =
      comparePlaybackPosition(
        fileA: fileIndex,
        msA: effectiveMs,
        fileB: bounds.first.audioFileIndex,
        msB: bounds.first.startMs - kTextLeadsPageStartToleranceMs,
      ) >=
      0;
  if (!afterStart) return false;
  return !textLeadsPastPageEnd(
    fileIndex: fileIndex,
    effectiveMs: effectiveMs,
    last: bounds.last,
  );
}

/// 句子 [cue] 是否属于这一屏：句首落在 `[first 句首, last 句首]` 之间（按播放顺序）。
///
/// 与 [textLeadsAudioOnPage] 的区别：这里判的是**当前句**而不是播放位置，用于
/// 「音频已经不在显示的这一屏」的判定（拖进度条 / ±N 秒 / 停在屏末后按播放播进了
/// 下一屏）——那时正文要跟到音频所在的屏，文字领读才有可停的屏末。
bool textLeadsCueOnPage({
  required AudioCue cue,
  required TextLeadsPageBounds bounds,
}) =>
    comparePlaybackPosition(
          fileA: cue.audioFileIndex,
          msA: cue.startMs,
          fileB: bounds.first.audioFileIndex,
          msB: bounds.first.startMs,
        ) >=
        0 &&
    comparePlaybackPosition(
          fileA: cue.audioFileIndex,
          msA: cue.startMs,
          fileB: bounds.last.audioFileIndex,
          msB: bounds.last.startMs,
        ) <=
        0;

/// 音频是否已离开显示的这一屏（文字领读下正文要不要跟到音频所在屏、被动播放要不要
/// 替用户翻章）：播放位置**和**当前句都不属于本屏才算离开。
///
/// 两个判据各守一种「其实还在本屏」：
/// * 位置在本屏（[textLeadsAudioOnPage]，含屏首容差）而当前句不在——停在上一屏末句
///   句末、翻到下一屏原地续播（[TextLeadsPageAction.resumeHere]）时，位置落在新屏首句
///   之前的静音里，当前句还是上一屏的末句（静音里不换句）。按当前句判会把正文拽回
///   上一屏，回报的旧屏又把音频 seek 回旧屏首句，翻屏被整个撤销（BUG-6362）。
/// * 当前句在本屏而位置不在——停在本屏屏末后按播放、播进下一屏首句之前的静音：位置已
///   过本屏末句句末，当前句仍是本屏末句，此刻还不该翻屏。
///
/// 拖进度条 / ±N 秒 / 播进下一屏的句子后，两者都不在本屏，正文跟过去。
bool textLeadsAudioLeftPage({
  required AudioCue cue,
  required int fileIndex,
  required int effectiveMs,
  required TextLeadsPageBounds bounds,
}) =>
    !textLeadsCueOnPage(cue: cue, bounds: bounds) &&
    !textLeadsAudioOnPage(
      fileIndex: fileIndex,
      effectiveMs: effectiveMs,
      bounds: bounds,
    );

/// 新的一屏上报后该做什么。
enum TextLeadsPageAction {
  /// 不动（音频已在本屏且没有停在屏末等续播，或用户自己暂停着且音频已在本屏）。
  none,

  /// 音频已在本屏开头（停在上一屏句末）：原地续播。
  resumeHere,

  /// 音频不在本屏：跳到本屏首句；[TextLeadsPageDecision.play] 决定跳完是否播放。
  seekToPageStart,
}

class TextLeadsPageDecision {
  const TextLeadsPageDecision(this.action, {this.play = false});

  final TextLeadsPageAction action;
  final bool play;

  @override
  bool operator ==(Object other) =>
      other is TextLeadsPageDecision &&
      other.action == action &&
      other.play == play;

  @override
  int get hashCode => Object.hash(action, play);

  @override
  String toString() => 'TextLeadsPageDecision($action, play: $play)';
}

/// 纯决策：屏换了（用户翻屏 / 跳章落地 / 显式跳句翻屏）之后音频怎么跟。
///
/// * 音频已在本屏：停在屏末等续播的 → 原地续播；其余不动（正在播就继续播，用户
///   暂停的保持暂停）。
/// * 音频不在本屏（翻到了别的屏）：跳到本屏首句。停在屏末等续播或正在播 → 跳完
///   接着播（「翻屏自动续播」与「播放中翻屏，音频跟过来」）；用户自己暂停的 →
///   只挪位置不起播，按播放时从这一屏开始。往回翻同样适用（重听这一屏）。
TextLeadsPageDecision decideTextLeadsPageChange({
  required bool audioOnPage,
  required bool pausedAtPageEnd,
  required bool playing,
}) {
  if (audioOnPage) {
    return pausedAtPageEnd
        ? const TextLeadsPageDecision(
            TextLeadsPageAction.resumeHere,
            play: true,
          )
        : const TextLeadsPageDecision(TextLeadsPageAction.none);
  }
  return TextLeadsPageDecision(
    TextLeadsPageAction.seekToPageStart,
    play: pausedAtPageEnd || playing,
  );
}
