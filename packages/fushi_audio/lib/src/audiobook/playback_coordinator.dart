/// 有声书播放协调状态机（架构重构 I3，审计 audiobook-controller-flag-state-machine）。
///
/// 播放控制器（app 的 `AudiobookPlayerController`）只负责 just_audio：把平台事实
/// （[AudiobookPlayerFacts]）与用户 / reader 的意图喂进来，执行这里发出的
/// [PlaybackCommand]。「此刻谁拥有播放位置 / 正文章节 / 视口」由本类的几块显式状态
/// 回答，每块是一个 sealed 类型，转移只在本文件里发生：
///
/// * [AudioPositionPhase]：位置 tick 可不可信——平稳 / 首次激活载入落点未落定
///   （BUG-3496）/ 显式 seek 在途（BUG-061、BUG-3798）/ 被新意图取代但平台还没回执
///   的 seek。
/// * [ReaderSectionPhase]：正文是否正在为音频跨章（跨章导航在飞，等落地回执）。
/// * [ReaderOwnership]：正文章节归谁——音频领、用户手动导航停在某句（音频换句才交还）、
///   调用方声明「马上由我定位音频与正文」（面板「章节」tab，BUG-3798）。
/// * [CueOncePreview]：单句试听（播到句末停、回原位）。
/// * [TextLeadsPhase]：文字领读（未请求 / 暂不生效 / 跟随 / 屏内待停 / 停在屏末）。
/// * [ImageDwellPhase]：插图停留（同 DOM 插图 / 整章插图），连同 reader 可见性。
///
/// 每次当前句通知都带一个 [RevealDecision]（不动 / 被动跟读 / 显式跳句一次 / 强制
/// 对齐），reader 只对它穷尽 `switch`，不再自己拼「强制 || 显式 || 被动」。
///
/// 以前这些是控制器里约二十个互相牵制的布尔 / 可空旗标，每个 tick 依次过六道
/// early-return，顺序本身承载语义，旗标组合与清理时机没人保证。现在新增场景就是加一个
/// 阶段或一个事件，`switch` 穷尽检查让漏掉的转移编译不过。
///
/// 纯 Dart、零 IO：命令是同步就地发出的（[PlaybackCommand] 由构造时给的 sink 立即
/// 执行），与旧控制器「判定中途直接调平台」的时序一致；测试用记录型 sink 表驱动覆盖。
/// cue 查找与 tick 判定都是 O(log n) / 单次线性扫描的轻计算，状态只有一个会话的几十
/// 个字段，不属于胖核心规则要求搬进 Rust 的计算型子系统（逐 tick 跨 FFI 反而更贵）。
library;

import 'audiobook_cue_index.dart';
import 'audiobook_model.dart';
import 'cue_edge_watch.dart';
import 'text_leads.dart';
import '../matching/subtitle_rematch_codec.dart';
import '../parsers/json_alignment_parser.dart';

// ── 输入：平台事实 ─────────────────────────────────────────────────────────────

/// 状态机判定时读的平台 / 会话事实，控制器按 just_audio 与 reader 的现值实现。
/// 每个读口都是「此刻」的值：命令执行后再读会读到执行后的状态，与旧控制器内联读
/// `_player` 的语义相同。
abstract interface class AudiobookPlayerFacts {
  /// 主播放器是否在播。
  bool get playing;

  /// 主播放器所在音频文件下标（未知按 0）。
  int get fileIndex;

  /// 主播放器报的文件内位置（毫秒），未经激活落点修正。
  int get positionMs;

  /// 平台是否仍在载入（just_audio `ProcessingState.loading`）。
  bool get platformLoading;

  /// 当前文件时长（毫秒），平台还没报出为 null。
  int? get durationMs;

  /// 播放速度。
  double get speed;

  /// 音画同步延迟（毫秒，正值 = 音频比文字先播）。
  int get delayMs;

  /// 用户的「跟随音频」开关。
  bool get followAudio;

  /// reader 当前挂载的章节下标（开书前 / 没有 reader 为 -1）。
  int get readerSection;
}

// ── 输出：命令 ─────────────────────────────────────────────────────────────────

/// 状态机发给控制器执行的副作用。控制器对它做穷尽 `switch`。
sealed class PlaybackCommand {
  const PlaybackCommand();
}

/// 暂停主播放器（平台层暂停；不是用户「暂停」意图，不作废插图停留）。
final class PauseMainPlayer extends PlaybackCommand {
  const PauseMainPlayer();

  @override
  bool operator ==(Object other) => other is PauseMainPlayer;

  @override
  int get hashCode => (PauseMainPlayer).hashCode;

  @override
  String toString() => 'PauseMainPlayer()';
}

/// 把主播放器移到（文件, 文件内毫秒）——单句试听回到原位。
final class SeekMainPlayer extends PlaybackCommand {
  const SeekMainPlayer({required this.fileIndex, required this.positionMs});

  final int fileIndex;
  final int positionMs;

  @override
  bool operator ==(Object other) =>
      other is SeekMainPlayer &&
      other.fileIndex == fileIndex &&
      other.positionMs == positionMs;

  @override
  int get hashCode => Object.hash(fileIndex, positionMs);

  @override
  String toString() => 'SeekMainPlayer($fileIndex, $positionMs)';
}

/// 请 reader 把正文跨到第 [sectionIndex] 章（跟随音频）。reader 落地后必须回
/// [AudiobookPlaybackCoordinator.notifySectionRestoreCompleted]，中止回
/// [AudiobookPlaybackCoordinator.abortChapterTransition]。
final class RequestCrossChapter extends PlaybackCommand {
  const RequestCrossChapter(this.sectionIndex);

  final int sectionIndex;

  @override
  bool operator ==(Object other) =>
      other is RequestCrossChapter && other.sectionIndex == sectionIndex;

  @override
  int get hashCode => sectionIndex.hashCode;

  @override
  String toString() => 'RequestCrossChapter($sectionIndex)';
}

/// 当前句 / 跟随状态变了：通知正文高亮、歌词、播放条等监听者。
///
/// [reveal] 是这一次通知「要不要把当前句滚进视口」的唯一答案（[RevealDecision]），
/// 在发出通知的同一刻由状态机算好：一次性的显式跳句 / 强制对齐只随它发出的那一次
/// 通知生效，不留到之后某次通知迟到生效。
final class NotifyCueListeners extends PlaybackCommand {
  const NotifyCueListeners([this.reveal = const NoReveal()]);

  final RevealDecision reveal;

  @override
  bool operator ==(Object other) =>
      other is NotifyCueListeners && other.reveal == reveal;

  @override
  int get hashCode => Object.hash(NotifyCueListeners, reveal);

  @override
  String toString() => 'NotifyCueListeners($reveal)';
}

/// 恢复主播放器（插图停留结束 / 变不可见提前结束）。控制器走统一的激活入口，不阻塞
/// 调用方。
final class ResumeMainPlayer extends PlaybackCommand {
  const ResumeMainPlayer();

  @override
  bool operator ==(Object other) => other is ResumeMainPlayer;

  @override
  int get hashCode => (ResumeMainPlayer).hashCode;

  @override
  String toString() => 'ResumeMainPlayer()';
}

/// 插图停留：排一只 [delay] 后到点的计时器，到点回
/// [AudiobookPlaybackCoordinator.onImageDwellTimerFired] 并带回 [token]。
final class ArmImageDwellTimer extends PlaybackCommand {
  const ArmImageDwellTimer(this.delay, this.token);

  final Duration delay;
  final int token;

  @override
  bool operator ==(Object other) =>
      other is ArmImageDwellTimer &&
      other.delay == delay &&
      other.token == token;

  @override
  int get hashCode => Object.hash(delay, token);

  @override
  String toString() => 'ArmImageDwellTimer(${delay.inSeconds}s, #$token)';
}

/// 撤掉 [ArmImageDwellTimer] 排的计时器。
final class CancelImageDwellTimer extends PlaybackCommand {
  const CancelImageDwellTimer();

  @override
  bool operator ==(Object other) => other is CancelImageDwellTimer;

  @override
  int get hashCode => (CancelImageDwellTimer).hashCode;

  @override
  String toString() => 'CancelImageDwellTimer()';
}

/// 整章插图停留结束（到点或被作废）：放行 reader 正在等的那次停留
/// （控制器 `awaitImageChapterPause` 的 Future）。等待方被放行后只收尾返回——恢复
/// 播放与否只由状态机在发这条命令的同一刻决定（[ResumeMainPlayer]）。
final class ReleaseImageChapterDwell extends PlaybackCommand {
  const ReleaseImageChapterDwell();

  @override
  bool operator ==(Object other) => other is ReleaseImageChapterDwell;

  @override
  int get hashCode => (ReleaseImageChapterDwell).hashCode;

  @override
  String toString() => 'ReleaseImageChapterDwell()';
}

/// 只有「显示句」（悬浮字幕 / 媒体通知副标题 / 迷你条）换了，正文高亮不动（novel-15）。
final class FireDisplayCueChanged extends PlaybackCommand {
  const FireDisplayCueChanged();

  @override
  bool operator ==(Object other) => other is FireDisplayCueChanged;

  @override
  int get hashCode => (FireDisplayCueChanged).hashCode;

  @override
  String toString() => 'FireDisplayCueChanged()';
}

/// 落一次播放进度；[force] 为假时只在整秒变化时真写（对齐 Sasayaki tick）。
final class SavePlaybackPosition extends PlaybackCommand {
  const SavePlaybackPosition({this.force = false});

  final bool force;

  @override
  bool operator ==(Object other) =>
      other is SavePlaybackPosition && other.force == force;

  @override
  int get hashCode => force.hashCode;

  @override
  String toString() => 'SavePlaybackPosition(force: $force)';
}

/// 句内时刻观察到点 / 退回（[CueEdgeWatch]），观察已撤下，控制器调它的回调。
final class FireCueEdgeWatch extends PlaybackCommand {
  const FireCueEdgeWatch(this.watch, this.event);

  final CueEdgeWatch watch;
  final CueEdgeWatchEvent event;

  @override
  bool operator ==(Object other) =>
      other is FireCueEdgeWatch &&
      identical(other.watch, watch) &&
      other.event == event;

  @override
  int get hashCode => Object.hash(identityHashCode(watch), event);

  @override
  String toString() => 'FireCueEdgeWatch($event)';
}

/// 文字领读：临近屏末，排一只 [delay] 后到点的精确停播计时器；到点回
/// [AudiobookPlaybackCoordinator.onPageStopTimerFired] 并带回 [bounds]。
final class ArmPageStopTimer extends PlaybackCommand {
  const ArmPageStopTimer(this.delay, this.bounds);

  final Duration delay;
  final TextLeadsPageBounds bounds;

  @override
  bool operator ==(Object other) =>
      other is ArmPageStopTimer &&
      other.delay == delay &&
      identical(other.bounds, bounds);

  @override
  int get hashCode => Object.hash(delay, identityHashCode(bounds));

  @override
  String toString() => 'ArmPageStopTimer(${delay.inMilliseconds}ms)';
}

/// 撤掉 [ArmPageStopTimer] 排的计时器。
final class CancelPageStopTimer extends PlaybackCommand {
  const CancelPageStopTimer();

  @override
  bool operator ==(Object other) => other is CancelPageStopTimer;

  @override
  int get hashCode => (CancelPageStopTimer).hashCode;

  @override
  String toString() => 'CancelPageStopTimer()';
}

/// 文字领读刚变成生效：请 reader 补报一次当前屏范围（只登记、不当翻屏）。
final class AnnounceTextLeadsActivated extends PlaybackCommand {
  const AnnounceTextLeadsActivated();

  @override
  bool operator ==(Object other) => other is AnnounceTextLeadsActivated;

  @override
  int get hashCode => (AnnounceTextLeadsActivated).hashCode;

  @override
  String toString() => 'AnnounceTextLeadsActivated()';
}

// ── 状态 ───────────────────────────────────────────────────────────────────────

/// 位置 tick 可不可信。
sealed class AudioPositionPhase {
  const AudioPositionPhase();
}

/// 平稳：tick 照常推进当前句、跨章、落库。
final class PositionSettled extends AudioPositionPhase {
  const PositionSettled();

  @override
  String toString() => 'PositionSettled()';
}

/// 首次激活平台的载入窗口（BUG-3496）：`load` 用 `preload:false` 设源，恢复位置只
/// 记在空闲播放器上，平台真正载入发生在第一次 play；Windows / Linux 的 media_kit
/// 先从 0 起播、报出时长后才 seek 到落点。落定前 tick 不推进、不跨章、不落库，对外
/// 位置报落点本身（[AudiobookPlaybackCoordinator.effectivePosition]）。
///
/// 「落定」看 [classifyActivationTick]；落定的 tick 照常处理，但回退挡板一直留到平台
/// 从落点往后真的播出 [kActivationSettleProgressMs]（或进到后面的文件）——时长到达
/// 那一帧的位置可能仍是回显值，mpv 的 seek 生效前还会再报一帧旧的 0 附近位置。
final class ActivationRestorePending extends AudioPositionPhase {
  const ActivationRestorePending({
    required this.fileIndex,
    required this.positionMs,
  });

  final int fileIndex;
  final int positionMs;

  @override
  String toString() => 'ActivationRestorePending($fileIndex, $positionMs)';
}

/// 显式 seek（跳句 / 单句试听 / 跨文件拖进度 / 换源）在途：`preload:false` 下跨文件
/// `seek(index:)` 的加载期先吐瞬态位置（0 / 旧文件章首），逐 tick 推进会造成「音频
/// 开头 → 章节开头 → 正确位置」三段跳（BUG-061）。
///
/// [platformOp] 非空 = 平台 seek 已下发、尚未返回：期间播放器的位置 / 文件下标仍是
/// seek 前的值，任何「按当前位置重算」都会解析出旧句（BUG-3798）。用编号而不是计数：
/// just_audio 0.9.42 Android 只在进入 READY 或下一次 seek 时回执，STATE_ENDED /
/// 出错 / dispose 不回，计数会被一次挂起的 seek 永久卡住；编号由更新的意图取代。
///
/// [targetCue]：跳句才有，平台在途期间它是「音频要去哪一句」的权威值。
final class ExplicitSeekPending extends AudioPositionPhase {
  const ExplicitSeekPending({
    required this.fileIndex,
    required this.positionMs,
    this.targetCue,
    this.platformOp,
  });

  final int fileIndex;
  final int positionMs;
  final AudioCue? targetCue;
  final int? platformOp;

  ExplicitSeekPending withPlatformOp(int? op) => ExplicitSeekPending(
    fileIndex: fileIndex,
    positionMs: positionMs,
    targetCue: targetCue,
    platformOp: op,
  );

  @override
  String toString() =>
      'ExplicitSeekPending($fileIndex, $positionMs, op: $platformOp)';
}

/// 显式 seek 已被用户的手动导航取代（tick 不再按它的目标抑制，BUG-903），但那次平台
/// seek 还没返回：换 cue 列表与章节落地回执仍不能按位置重算（位置是 seek 前的）。
final class SupersededSeekAwaitingPlatform extends AudioPositionPhase {
  const SupersededSeekAwaitingPlatform(this.platformOp);

  final int platformOp;

  @override
  String toString() => 'SupersededSeekAwaitingPlatform(op: $platformOp)';
}

/// 正文是否正在为音频跨章。
sealed class ReaderSectionPhase {
  const ReaderSectionPhase();
}

/// 没有在飞的跨章导航。
final class ReaderSectionSettled extends ReaderSectionPhase {
  const ReaderSectionSettled();

  @override
  String toString() => 'ReaderSectionSettled()';
}

/// 跨章导航在飞（[RequestCrossChapter] 已发，或 reader 用 `holdChapterTransition`
/// 持住）：当前句冻结、不再发跨章，等 reader 的落地回执 / 中止。
///
/// [recheckOnReceipt]：期间发生过显式跳句，它的跨章判定被挡下，由这次导航的落地回执
/// 补判一次（BUG-3798）。导航被取消 / 中止时随阶段一起作废。
///
/// [imageSequence]：reader 正在走「跨章途经纯图片章」的多步停留序列（TODO-1037），
/// 守卫归序列所有：中间章的落地回执不是序列终点（不放守卫、不重算），单章导航的
/// 取消 / 中止、歌词模式脱开、手动导航都不放它，只有序列收尾
/// （[AudiobookPlaybackCoordinator.endImageChapterSequence]）把它交还普通跨章守卫。
final class CrossChapterPending extends ReaderSectionPhase {
  const CrossChapterPending({
    this.recheckOnReceipt = false,
    this.imageSequence = false,
  });

  final bool recheckOnReceipt;
  final bool imageSequence;

  CrossChapterPending copyWith({bool? recheckOnReceipt, bool? imageSequence}) =>
      CrossChapterPending(
        recheckOnReceipt: recheckOnReceipt ?? this.recheckOnReceipt,
        imageSequence: imageSequence ?? this.imageSequence,
      );

  @override
  String toString() =>
      'CrossChapterPending(recheck: $recheckOnReceipt, '
      'imageSequence: $imageSequence)';
}

/// 一次通知「要不要把当前句滚进视口」，随 [NotifyCueListeners] 发出。reader 只对它
/// 做穷尽 `switch`，不再自己拼旗标。
sealed class RevealDecision {
  const RevealDecision();
}

/// 不动视口（暂停态被动高亮、跟随关、正文脱开、单句试听……）。
final class NoReveal extends RevealDecision {
  const NoReveal();

  @override
  bool operator ==(Object other) => other is NoReveal;

  @override
  int get hashCode => (NoReveal).hashCode;

  @override
  String toString() => 'NoReveal()';
}

/// 被动跟读：跟随开、按过播放、正在播、非单句试听（文字领读时只在音频离开本屏时）。
/// reader 可以按自己的渲染差分决定只在句子变了时滚。
final class PassiveReveal extends RevealDecision {
  const PassiveReveal();

  @override
  bool operator ==(Object other) => other is PassiveReveal;

  @override
  int get hashCode => (PassiveReveal).hashCode;

  @override
  String toString() => 'PassiveReveal()';
}

/// 只随一次通知生效的 reveal。
sealed class OneShotReveal extends RevealDecision {
  const OneShotReveal();
}

/// 显式跳句落定的那一次：暂停中也让视口跟到 [cue]（反馈 yk2XDOGh-H）。只在正文跟随
/// 开着、且当前句就是 [cue] 时发出。
final class NavigationReveal extends OneShotReveal {
  const NavigationReveal(this.cue);

  final AudioCue cue;

  @override
  bool operator ==(Object other) =>
      other is NavigationReveal && identical(other.cue, cue);

  @override
  int get hashCode => identityHashCode(cue);

  @override
  String toString() => 'NavigationReveal()';
}

/// 强制把正文对齐到音频所在句（打开跟随 / 插图停留结束 / 停留中按播放），越过「按过
/// 播放」与暂停。歌词模式里它让歌词层把当前行滚回居中（BUG-757）。
final class ForceReveal extends OneShotReveal {
  const ForceReveal();

  @override
  bool operator ==(Object other) => other is ForceReveal;

  @override
  int get hashCode => (ForceReveal).hashCode;

  @override
  String toString() => 'ForceReveal()';
}

/// 文字领读（音频播到当前屏末句句末就停、翻屏续播）的阶段。
sealed class TextLeadsPhase {
  const TextLeadsPhase();

  /// 当前登记的屏范围（不生效 / 还没报上来为 null）。
  TextLeadsPageBounds? get bounds => null;
}

/// reader 没选文字领读（或不在 VN 模式）。
final class TextLeadsNotRequested extends TextLeadsPhase {
  const TextLeadsNotRequested();

  @override
  String toString() => 'TextLeadsNotRequested()';
}

/// reader 选了，但跟随音频关着或在歌词模式：暂不生效，屏范围不保留。
final class TextLeadsSuspended extends TextLeadsPhase {
  const TextLeadsSuspended();

  @override
  String toString() => 'TextLeadsSuspended()';
}

/// 生效、照常跟随；上一 tick 不在本屏内（或还没报屏范围），越过屏末不停。
final class TextLeadsFollowing extends TextLeadsPhase {
  const TextLeadsFollowing([this.bounds]);

  @override
  final TextLeadsPageBounds? bounds;

  @override
  String toString() => 'TextLeadsFollowing(bounds: ${bounds != null})';
}

/// 上一 tick 音频在本屏内：从屏内播到屏末这一次越过就停（显式 seek / 新范围 / 停止
/// 都回到 [TextLeadsFollowing]）。[timerArmed]：临近屏末已排精确停播计时器。
final class TextLeadsArmedForPageEnd extends TextLeadsPhase {
  const TextLeadsArmedForPageEnd(this.bounds, {this.timerArmed = false});

  @override
  final TextLeadsPageBounds bounds;
  final bool timerArmed;

  @override
  String toString() => 'TextLeadsArmedForPageEnd(timer: $timerArmed)';
}

/// 播到屏末已停，等用户翻屏（原地续播）或按播放。
final class TextLeadsPausedAtPageEnd extends TextLeadsPhase {
  const TextLeadsPausedAtPageEnd(this.bounds);

  @override
  final TextLeadsPageBounds bounds;

  @override
  String toString() => 'TextLeadsPausedAtPageEnd()';
}

/// 插图停留（遇到插图暂停几秒让用户看，到点自恢复）的阶段。
sealed class ImageDwellPhase {
  const ImageDwellPhase();
}

/// 没有在途的停留。
final class NoImageDwell extends ImageDwellPhase {
  const NoImageDwell();

  @override
  String toString() => 'NoImageDwell()';
}

/// 同一章 DOM 里两句之间跨过插图的停留（reader 调用方不等待）。
/// [readerMovedAway]：窗口内用户手动翻走了，到点恢复时不把正文拽回音频（BUG-890）。
final class InlineImageDwell extends ImageDwellPhase {
  const InlineImageDwell({required this.token, this.readerMovedAway = false});

  final int token;
  final bool readerMovedAway;

  @override
  String toString() => 'InlineImageDwell(#$token, moved: $readerMovedAway)';
}

/// 跨章途经整章插图的停留（TODO-1037）：reader 等它结束再走下一张。到点或被作废都
/// 必须发 [ReleaseImageChapterDwell]，否则 reader 的跨章序列永久挂起（TODO-2389）。
final class ImageChapterDwell extends ImageDwellPhase {
  const ImageChapterDwell({required this.token});

  final int token;

  @override
  String toString() => 'ImageChapterDwell(#$token)';
}

/// 正文章节此刻归谁。
sealed class ReaderOwnership {
  const ReaderOwnership();
}

/// 音频领：当前句换到别的章就跟过去（受跟随开关与「按过播放」约束）。
final class AudioLeadsReader extends ReaderOwnership {
  const AudioLeadsReader();

  @override
  String toString() => 'AudioLeadsReader()';
}

/// 用户手动导航（目录 / 链接 / 搜索 / 书签 / 翻页，或「由调用方定位正文」的跳句）
/// 停在 [cue] 那一刻：音频仍在这一句期间不把正文拽回去，换句即交还音频。
final class UserHoldsReaderOnCue extends ReaderOwnership {
  const UserHoldsReaderOnCue(this.cue);

  final AudioCue cue;

  @override
  String toString() => 'UserHoldsReaderOnCue()';
}

/// 调用方已宣布「音频马上由我跳句、正文也由我跳章」（有声书面板「章节」tab）：那次
/// 跳句发出前一律不发自动跨章（BUG-3798）。跳句一进门就解除。
final class CallerPositionsReader extends ReaderOwnership {
  const CallerPositionsReader();

  @override
  String toString() => 'CallerPositionsReader()';
}

/// 单句试听：播到 [stopAtMs]（音频时基，当前文件内）暂停；[returnTo] 非空时回到那里。
final class CueOncePreview {
  const CueOncePreview({required this.stopAtMs, this.returnTo});

  final int stopAtMs;
  final ({int fileIndex, int positionMs})? returnTo;
}

/// 片段试听（`playRange`：制卡 / 查词里点句子音频）这一主播放器之外的第二个占有者
/// 的阶段（审计 ClipPreview(returnTo)）。片段在播期间状态机不直接恢复主播放器：
/// 凡是状态机自己要恢复主播放器的转移（插图停留到点、变不可见、整章插图停留到点、
/// 文字领读翻屏续播）都只记成「片段结束后恢复」，片段结束时按
/// [ClipPreview.resumeMainAfter] 一次决定。用户直接下的起播（播放键、单句试听、从本句
/// 连续播放）是用户意图，不受这一阶段约束。
sealed class ClipPreviewPhase {
  const ClipPreviewPhase();
}

/// 没有片段在播，主播放器归正文朗读。
final class NoClipPreview extends ClipPreviewPhase {
  const NoClipPreview();

  @override
  String toString() => 'NoClipPreview()';
}

/// 片段在播。[token] 标识这一段（片段换片段沿用上一段的恢复意图、换新编号），控制器
/// 收尾时带回，编号对不上（收尾途中又起了新片段 / 已停播）就不结束；
/// [resumeMainAfter]：片段结束后要不要恢复主播放器；[snapReaderAfter]：恢复的同时
/// 把正文拉回当前句（被推迟的同 DOM 插图停留到点要做的那一步，只跟着真正的恢复做）。
final class ClipPreview extends ClipPreviewPhase {
  const ClipPreview({
    required this.token,
    required this.resumeMainAfter,
    this.snapReaderAfter = false,
  });

  final int token;
  final bool resumeMainAfter;
  final bool snapReaderAfter;

  @override
  String toString() =>
      'ClipPreview(#$token, resumeMainAfter: $resumeMainAfter, '
      'snapReaderAfter: $snapReaderAfter)';
}

/// [classifyActivationTick] 的结论。
enum ActivationRestoreTick { transient, unreachable, landed }

/// 显式 seek / 激活落点的落定容差（毫秒）：约两个 125 ms tick，吸收载入后的首帧抖动。
const int kExplicitSeekLandingToleranceMs = 300;

/// 激活落点落定后，从落点往后真实播出这么多才撤掉回退挡板。
const int kActivationSettleProgressMs = 1000;

/// 显式 seek 是否「落定」：已切到目标文件、且位置到达 `targetMs - toleranceMs`。
bool reachedExplicitSeekTarget({
  required int currentFileIndex,
  required int posMs,
  required int targetFileIndex,
  required int targetMs,
  int toleranceMs = kExplicitSeekLandingToleranceMs,
}) => currentFileIndex == targetFileIndex && posMs >= targetMs - toleranceMs;

/// 首次激活载入窗口里一个 tick 的分类（BUG-3496）。
///
/// * transient：平台仍在 loading（media_kit 在 `open()` 后、mpv 真 seek 前会回显一帧
///   「恰为 initialPosition」的位置）、还没报出时长，或位置低于落点−容差 / 还在更前的
///   文件——挡住。
/// * unreachable：同一文件、时长已知且落点超出时长，平台永远到不了它，放行并解除。
/// * landed：平台已载入、位置到了落点（或已进到后面的文件）。
ActivationRestoreTick classifyActivationTick({
  required bool platformLoading,
  required int? durationMs,
  required int currentFileIndex,
  required int posMs,
  required int targetFileIndex,
  required int targetMs,
  int toleranceMs = kExplicitSeekLandingToleranceMs,
}) {
  if (platformLoading || durationMs == null || durationMs <= 0) {
    return ActivationRestoreTick.transient;
  }
  if (currentFileIndex > targetFileIndex) return ActivationRestoreTick.landed;
  if (currentFileIndex < targetFileIndex) {
    return ActivationRestoreTick.transient;
  }
  if (targetMs > durationMs) return ActivationRestoreTick.unreachable;
  if (posMs >= targetMs - toleranceMs) return ActivationRestoreTick.landed;
  return ActivationRestoreTick.transient;
}

/// 当前句所属章 [cueSec] 与 reader 实际挂载章 [currentSec] 是否应触发跨章跟随。
/// `currentSec < 0`（reader 未就绪）或同章不跳；跟随关 / 还没按过播放（非 bypass）也
/// 不跳——后者正是首次「从本句播放」跨章被挡、需点两次的根因（BUG-069）。
bool shouldFollowAudioAcrossChapter({
  required int cueSec,
  required int currentSec,
  required bool followAudio,
  required bool hasPlayedOnce,
  bool bypassPlayGuard = false,
}) {
  if (currentSec < 0) return false;
  if (cueSec == currentSec) return false;
  if (!followAudio) return false;
  if (!bypassPlayGuard && !hasPlayedOnce) return false;
  return true;
}

// ── 状态机 ─────────────────────────────────────────────────────────────────────

class AudiobookPlaybackCoordinator {
  AudiobookPlaybackCoordinator({
    required AudiobookPlayerFacts facts,
    required void Function(PlaybackCommand command) execute,
    Duration positionPollPeriod = const Duration(milliseconds: 125),
  }) : _facts = facts,
       _execute = execute,
       _positionPollPeriod = positionPollPeriod;

  final AudiobookPlayerFacts _facts;
  final void Function(PlaybackCommand command) _execute;
  final Duration _positionPollPeriod;

  void _emit(PlaybackCommand command) => _execute(command);

  // ── 状态块 ──────────────────────────────────────────────────────────────────

  AudioPositionPhase _position = const PositionSettled();
  ReaderSectionPhase _section = const ReaderSectionSettled();
  ReaderOwnership _ownership = const AudioLeadsReader();
  CueOncePreview? _cueOnce;

  AudioPositionPhase get positionPhase => _position;
  ReaderSectionPhase get sectionPhase => _section;
  ReaderOwnership get ownership => _ownership;
  CueOncePreview? get cueOncePreview => _cueOnce;

  /// 跨章导航在飞。
  bool get crossChapterPending => _section is CrossChapterPending;

  /// 显式 seek 的落定窗口（tick 抑制）是否开着。
  bool get explicitSeekLanding => _position is ExplicitSeekPending;

  /// 最近一次显式 seek 的平台操作是否还没返回。
  bool get platformSeekPending => switch (_position) {
    ExplicitSeekPending(:final int? platformOp) => platformOp != null,
    SupersededSeekAwaitingPlatform() => true,
    PositionSettled() || ActivationRestorePending() => false,
  };

  /// 首次激活的恢复落点是否还没落定。
  bool get activationRestorePending => _position is ActivationRestorePending;

  /// 面板「章节」tab 的组合操作是否持着自动跨章。
  bool get crossChapterHeldForCallerSeek => _ownership is CallerPositionsReader;

  int _platformOpSeq = 0;

  /// 跨章途经纯图片章的停留序列是否在途（见 [CrossChapterPending.imageSequence]）。
  bool get imageChapterSequenceActive => switch (_section) {
    CrossChapterPending(:final bool imageSequence) => imageSequence,
    ReaderSectionSettled() => false,
  };

  /// 正文面脱开（歌词模式）：正文不跟随音频，不发跨章、不拽正文视口。
  bool _readerDetached = false;
  bool get readerDetached => _readerDetached;

  bool get _effectiveFollowAudio => _facts.followAudio && !_readerDetached;

  // ── reveal ──────────────────────────────────────────────────────────────────

  /// 对齐 Sasayaki `hasPlayedOnce`：首次播放之前不允许跨章自动翻页（打开书 / 恢复
  /// 位置时 cue 与 reader 当前章不一致是常态）。换书复位。
  bool _hasPlayedOnce = false;
  bool get hasPlayedOnce => _hasPlayedOnce;

  /// 本次事件处理里登记、要随下一次 [NotifyCueListeners] 发出的一次性 reveal。只在
  /// 一次同步事件处理内存活：登记它的事件要么接着发通知（随通知发出并清掉），要么
  /// 发了跨章请求（跨章落地本身就把正文定到这一句，就地作废）。
  OneShotReveal? _oneShotReveal;

  // ── 插图停留 ────────────────────────────────────────────────────────────────

  ImageDwellPhase _dwell = const NoImageDwell();
  int _dwellSeq = 0;

  /// 阅读器此刻是否对用户可见（BUG-3777 D）：看不见时没有插图可看，停留只剩副作用
  /// （iOS 后台挂起后恢复计时器不触发、Android 前台服务降级），所以不发起停留，变不
  /// 可见那一刻在途的停留立即结束并恢复播放。
  bool _readerVisible = true;

  ImageDwellPhase get imageDwell => _dwell;
  bool get readerVisible => _readerVisible;

  // ── 片段试听 ────────────────────────────────────────────────────────────────

  ClipPreviewPhase _clip = const NoClipPreview();
  int _clipSeq = 0;

  ClipPreviewPhase get clipPreview => _clip;

  // ── 文字领读 ────────────────────────────────────────────────────────────────

  TextLeadsPhase _textLeads = const TextLeadsNotRequested();
  TextLeadsPhase get textLeadsPhase => _textLeads;

  // ── 跳转序号 ────────────────────────────────────────────────────────────────

  int _playbackJumpSerial = 0;

  /// 播放位置被非连续移动的次数（只增不减）。歌词「弹出停留」据此区分「顺着播过去」
  /// 与「跳过去」。
  int get playbackJumpSerial => _playbackJumpSerial;

  void notePlaybackJump() => _playbackJumpSerial++;

  // ── cue 表 ──────────────────────────────────────────────────────────────────

  /// 当前章 cue，按播放顺序排好（[AudiobookCueIndex.comparePlaybackOrder]）。
  List<AudioCue> _chapterCues = const <AudioCue>[];
  List<AudioCue>? _chapterCuesSource;
  int _chapterCuesSourceLength = -1;

  List<AudioCue> _allBookCues = const <AudioCue>[];
  Map<int, int> _allBookCueIdToIndex = const <int, int>{};
  List<AudioCue>? _allBookCuesSource;
  int _allBookCuesSourceLength = -1;

  List<AudioCue> get chapterCues => _chapterCues;
  List<AudioCue> get allBookCues => _allBookCues;

  AudioCue? _currentCue;
  int _currentCueIndex = -1;
  AudioCue? _lastDisplayCue;

  /// 正文跟随句（reader 高亮的权威值）。句间静音里保持上一句（BUG-074 家族）。
  AudioCue? get currentCue => _currentCue;
  int get currentCueIndex => _currentCueIndex;

  /// 播放器此刻所在句（整书下标），每 tick 按真实位置更新，**不受**跨章冻结
  /// （BUG-3777 R1）。-1 = 自上次跨章开始还没有可信 tick。
  int _playbackAllBookIdx = -1;

  CueEdgeWatch? _cueEdgeWatch;
  CueEdgeWatch? get cueEdgeWatch => _cueEdgeWatch;

  TextLeadsPageBounds? get pageBounds => _textLeads.bounds;
  bool get pausedAtPageEnd => _textLeads is TextLeadsPausedAtPageEnd;

  /// 文字领读此刻是否生效：reader 条件 + 跟随开着 + 不在歌词模式。
  bool get textLeads => switch (_textLeads) {
    TextLeadsNotRequested() || TextLeadsSuspended() => false,
    TextLeadsFollowing() ||
    TextLeadsArmedForPageEnd() ||
    TextLeadsPausedAtPageEnd() => true,
  };

  // ── 位置 ────────────────────────────────────────────────────────────────────

  /// 播放位置的唯一读口：首次激活的落点没落定时，播放器报的是平台载入瞬态，一律以
  /// 落点本身代替。
  ({int fileIndex, int positionMs}) get effectivePosition {
    final int rawIndex = _facts.fileIndex;
    final int rawMs = _facts.positionMs;
    final AudioPositionPhase phase = _position;
    if (phase is ActivationRestorePending &&
        (rawIndex < phase.fileIndex ||
            (rawIndex == phase.fileIndex &&
                rawMs < phase.positionMs - kExplicitSeekLandingToleranceMs))) {
      return (fileIndex: phase.fileIndex, positionMs: phase.positionMs);
    }
    return (fileIndex: rawIndex, positionMs: rawMs);
  }

  int _effectiveMs(int posMs) => (posMs - _facts.delayMs).clamp(0, 1 << 30);

  // ── 会话生命周期 ────────────────────────────────────────────────────────────

  /// 换书（`load`）：上一本书的协调状态全部作废。调用方先把新书的跟随开关写好。
  void resetForLoad() {
    _endImageDwell();
    if (textLeads) _setTextLeads(const TextLeadsFollowing());
    _applyTextLeadsInputs(requested: _textLeads is! TextLeadsNotRequested);
    _hasPlayedOnce = false;
    _oneShotReveal = null;
    _section = const ReaderSectionSettled();
    if (_ownership is CallerPositionsReader) {
      _ownership = const AudioLeadsReader();
    }
    _position = const PositionSettled();
  }

  /// 停播（退出阅读器）：平台不会再回在途的 seek；屏末停播与插图停留作废。
  void onStopped() {
    _clip = const NoClipPreview();
    _endImageDwell();
    _textLeadsBackToFollowing();
    abandonUnansweredSeek();
  }

  /// 销毁：撤掉句内观察、计时器与在途停留（幂等）。
  void onDisposed() {
    _cueEdgeWatch = null;
    _clip = const NoClipPreview();
    _endImageDwell();
    _disarmPageEnd();
    abandonUnansweredSeek();
  }

  // ── 播放意图 ────────────────────────────────────────────────────────────────

  /// 用户按播放（播放条 / 锁屏 / 耳机）。首次播放之后才允许跨章自动翻页；手动导航
  /// 护栏交还音频；文字领读停在屏末时按播放 = 接着往下播。插图停留中按播放是显式
  /// 「继续听书」：停留作废，正文从插图拉回当前句（否则计时器到点见已在播放而不再
  /// 对齐，视口卡在插图上直到下一句）。
  void onPlayRequested() {
    _hasPlayedOnce = true;
    _releaseUserHold();
    _leavePausedAtPageEnd();
    if (_dwell is! NoImageDwell) {
      _endImageDwell();
      snapReaderToAudio();
    }
  }

  /// 不经 [onPlayRequested] 的起播（从本句连续播放、文字领读翻屏续播）。
  void markPlayedOnce() {
    _hasPlayedOnce = true;
  }

  /// 用户暂停：不再算「停在屏末等续播」，撤掉精确停播计时器；插图停留作废且不再
  /// 自恢复（用户刚暂停的不能被到点的停留又播起来）；片段在播时片段结束也不再恢复
  /// 主播放器。
  void onUserPause() {
    _endImageDwell();
    final ClipPreviewPhase clip = _clip;
    if (clip is ClipPreview) {
      _clip = ClipPreview(token: clip.token, resumeMainAfter: false);
    }
    switch (_textLeads) {
      case TextLeadsPausedAtPageEnd(:final TextLeadsPageBounds bounds):
        _setTextLeads(TextLeadsFollowing(bounds));
      case TextLeadsArmedForPageEnd(:final TextLeadsPageBounds bounds):
        // 越界判定保留（续播后从屏内播到屏末照样停），只撤计时器。
        _setTextLeads(TextLeadsArmedForPageEnd(bounds));
      case TextLeadsNotRequested():
      case TextLeadsSuspended():
      case TextLeadsFollowing():
        break;
    }
  }

  /// 首次激活平台前调用（见 [ActivationRestorePending]）：只在播放器仍空闲、挂着非零
  /// 起播位置时武装；已载入的平台上 play 不经过载入，没有清零窗口。
  void armActivationRestore({required bool platformIdleWithSource}) {
    if (!platformIdleWithSource) return;
    final AudioPositionPhase phase = _position;
    switch (phase) {
      case SupersededSeekAwaitingPlatform():
        return;
      case ExplicitSeekPending(
        :final int? platformOp,
        :final int fileIndex,
        :final int positionMs,
      ):
        // 空闲播放器上的显式 seek 只是记下了落点；首次激活的载入窗口判据更严（等平台
        // 载入、报出时长、真的播出去），由它接管同一个落点。平台 seek 还在途、或落点
        // 是文件开头（没有清零窗口可挡）时保留显式 seek 的落定窗口。
        if (platformOp != null || positionMs <= 0) return;
        _position = ActivationRestorePending(
          fileIndex: fileIndex,
          positionMs: positionMs,
        );
      case PositionSettled():
      case ActivationRestorePending():
        final int positionMs = _facts.positionMs;
        _position = positionMs <= 0
            ? const PositionSettled()
            : ActivationRestorePending(
                fileIndex: _facts.fileIndex,
                positionMs: positionMs,
              );
    }
  }

  /// 用户手动改位置（拖进度条 / 快进快退）：取代任何在途的显式 seek（含平台窗口，那次
  /// 回执可能永远不来），按意图登记跳转。在 duration 守卫之前调用：物理 seek 下不下发
  /// 不影响「离开旧目标」的意图（BUG-903）。
  void onManualSeek() {
    _textLeadsBackToFollowing();
    if (_position is! ActivationRestorePending) {
      _position = const PositionSettled();
    }
    notePlaybackJump();
  }

  /// 首次激活落点没落定时用户拖了进度：平台已离开 loading 时 seek 真会下发，落点改成
  /// 用户要的位置（瞬态照旧挡住）；loading 期 just_audio 丢弃 seek，落点不改。
  void retargetActivationRestore(int positionMs) {
    if (_position is! ActivationRestorePending || _facts.platformLoading)
      return;
    _position = ActivationRestorePending(
      fileIndex: _facts.fileIndex,
      positionMs: positionMs,
    );
  }

  /// 立起显式 seek 的落定窗口（取代首次激活落点）。
  void beginExplicitSeek(int fileIndex, int positionMs, {AudioCue? targetCue}) {
    _disarmPageEnd();
    _position = ExplicitSeekPending(
      fileIndex: fileIndex,
      positionMs: positionMs,
      targetCue: targetCue,
    );
  }

  /// 显式 seek 的平台操作（seek / 整列换源）即将下发：登记平台窗口，返回操作编号。
  int platformSeekIssued() {
    notePlaybackJump();
    final int op = ++_platformOpSeq;
    final AudioPositionPhase phase = _position;
    _position = phase is ExplicitSeekPending
        ? phase.withPlatformOp(op)
        : SupersededSeekAwaitingPlatform(op);
    return op;
  }

  /// 平台操作返回（成功或抛错）：已被更新的意图取代的旧操作不关新操作的窗口。
  void platformSeekReturned(int op) {
    final AudioPositionPhase phase = _position;
    switch (phase) {
      case ExplicitSeekPending(:final int? platformOp) when platformOp == op:
        _position = phase.withPlatformOp(null);
      case SupersededSeekAwaitingPlatform(:final int platformOp)
          when platformOp == op:
        _position = const PositionSettled();
      default:
        break;
    }
  }

  /// 显式 seek 的平台操作抛错：若窗口仍是这次的目标就关掉。
  void explicitSeekFailed(int fileIndex, int positionMs) {
    final AudioPositionPhase phase = _position;
    if (phase is ExplicitSeekPending &&
        phase.fileIndex == fileIndex &&
        phase.positionMs == positionMs) {
      _clearExplicitSeekSuppression();
    }
  }

  /// 复位显式 seek 的 tick 抑制（上下文边界 / 新的用户意图）。平台窗口还开着时转成
  /// [SupersededSeekAwaitingPlatform]——位置仍是 seek 前的。
  void _clearExplicitSeekSuppression() {
    final AudioPositionPhase phase = _position;
    if (phase is! ExplicitSeekPending) return;
    final int? op = phase.platformOp;
    _position = op == null
        ? const PositionSettled()
        : SupersededSeekAwaitingPlatform(op);
  }

  /// 平台已进入「不会再回这次 seek」的状态（进入播完终态 / 播放出错 / stop）：关掉
  /// 平台窗口与抑制窗。暂停**不**关：暂停态 ExoPlayer 仍会进 READY 并回执（BUG-3798）。
  void abandonUnansweredSeek() {
    final AudioPositionPhase phase = _position;
    if (phase is ExplicitSeekPending ||
        phase is SupersededSeekAwaitingPlatform) {
      _position = const PositionSettled();
    }
  }

  // ── 跳句 ────────────────────────────────────────────────────────────────────

  /// 跳句（[skipToCue] 漏斗）一进门：解除面板组合操作的持有；[callerPositionsReader]
  /// 时目标句登记为手动导航护栏（音频播到下一句才恢复跟随）。
  void beginSkipToCue(AudioCue cue, {required bool callerPositionsReader}) {
    _ownership = callerPositionsReader
        ? UserHoldsReaderOnCue(cue)
        : const AudioLeadsReader();
    _cueOnce = null;
    _leavePausedAtPageEnd();
  }

  /// 跳句的平台 seek 已返回：把目标句写成当前句（不依赖瞬态位置，落定窗口保持到
  /// tick 到位）；目标不在当前章表里时按位置即时定位、不抑制。
  ///
  /// 不碰跨章守卫：守卫属于 reader 侧仍在飞的导航，只能由它的落地回执 / 中止释放；
  /// 期间被挡下的跨章判定登记给落地回执补判（BUG-3798）。
  void landSkipToCue(
    AudioCue cue, {
    required bool revealReader,
    required bool callerPositionsReader,
  }) {
    final bool navigationReveal =
        revealReader && !callerPositionsReader && _effectiveFollowAudio;
    // 按身份而不是对象引用找目标句：seek 在途期间 reader 可能重灌了新对象的 cue 列表。
    final int idx = _indexInChapter(cue);
    if (idx >= 0) {
      _currentCueIndex = idx;
      _currentCue = cue;
      if (navigationReveal) _oneShotReveal = NavigationReveal(cue);
      final ReaderSectionPhase section = _section;
      if (section is CrossChapterPending) {
        _section = section.copyWith(recheckOnReceipt: true);
      }
      // 显式导航跨章不看「按过播放」：暂停中跳到别章的句子，正文同样跟过去。
      _maybeRequestCrossChapter(cue, bypassPlayGuard: navigationReveal);
      _notifyCueListeners();
      return;
    }
    final AudioPositionPhase phase = _position;
    if (phase is ExplicitSeekPending && phase.platformOp == null) {
      _position = const PositionSettled();
    }
    if (navigationReveal) _oneShotReveal = NavigationReveal(cue);
    tick(_facts.positionMs);
    // 目标句与当前句相同时 tick 不通知；登记还没随通知发出就补一次。
    if (_oneShotReveal != null) _notifyCueListeners();
  }

  /// 单句试听开始：播到 [stopAtMs] 停，回到 [returnTo]。
  void beginCueOnce({
    required int stopAtMs,
    required ({int fileIndex, int positionMs}) returnTo,
  }) {
    _cueOnce = CueOncePreview(stopAtMs: stopAtMs, returnTo: returnTo);
  }

  /// 单句试听的平台 seek 已返回：写入目标句。
  void landCueOnce(AudioCue cue) {
    final int idx = _indexInChapter(cue);
    if (idx < 0) return;
    _currentCueIndex = idx;
    _currentCue = cue;
    _notifyCueListeners();
  }

  /// 取消单句试听（播放 / 暂停切换、连续播放）。
  void cancelCueOnce() {
    _cueOnce = null;
  }

  /// 按源位置恢复 / 整列换源：当前句作废，手动导航护栏与单句试听一并撤掉。不清跨章
  /// 守卫——它属于 reader 侧在飞的导航（BUG-3798）。
  void onSourceRepositioned() {
    _releaseUserHold();
    _cueOnce = null;
    _currentCue = null;
    _currentCueIndex = -1;
  }

  int _indexInChapter(AudioCue cue) => _chapterCues.indexWhere(
    (AudioCue c) => AudiobookCueIndex.isSameCue(c, cue),
  );

  // ── cue 表 ──────────────────────────────────────────────────────────────────

  /// 换当前章 cue 表。同一个列表对象原样再灌（reader 每装一章文档都这么做）只跳过
  /// 「复制 + 排序」；下面的守卫期下标重映射、当前句身份保留、按位置重算一步不省。
  void setChapterCues(List<AudioCue> cues) {
    final bool sameList =
        identical(cues, _chapterCuesSource) &&
        cues.length == _chapterCuesSourceLength;
    if (!sameList) {
      _chapterCues = List<AudioCue>.from(cues)
        ..sort(AudiobookCueIndex.comparePlaybackOrder);
      _chapterCuesSource = cues;
      _chapterCuesSourceLength = cues.length;
    }
    // 跨章在飞 / 显式 seek 的平台操作在途：只换列表、保住当前句（守卫期间重算会把
    // 当前句卡成 null 或解析出 seek 前那一句，BUG-3798）。当前句的下标必须指向新列表，
    // 否则落地回执的重算把新列表里同下标那句判成「未变」，高亮冻结在旧章。
    if (_section is CrossChapterPending || platformSeekPending) {
      final AudioCue? kept = _currentCue;
      _currentCueIndex = kept == null ? -1 : _indexInChapter(kept);
      return;
    }
    // 换 cue 列表是上下文边界：显式 seek 抑制窗失效（W-2）。
    _clearExplicitSeekSuppression();
    // BUG-2781：换 cue 列表不是音频推进。旧当前句仍在新列表里就保住身份（只换下标），
    // 否则按位置重算出的同一句会被当成「换句」——清手动翻页护栏、无视暂停发跨章。
    final AudioCue? previousCue = _currentCue;
    _currentCue = null;
    _currentCueIndex = -1;
    if (previousCue != null) {
      final int kept = _indexInChapter(previousCue);
      if (kept >= 0) {
        _currentCueIndex = kept;
        _currentCue = _chapterCues[kept];
      }
    }
    tick(_facts.positionMs);
    _notifyCueListeners();
  }

  /// 换整书 cue 表。播放所在句按身份映射进新列表（BUG-4202）：跨章过渡期间装章重灌
  /// 同一份整书 cue，置 -1 会让歌词高亮往回跳一下。
  void setAllBookCues(List<AudioCue> cues) {
    final int previousPlaybackIdx = _playbackAllBookIdx;
    final AudioCue? playbackCue =
        previousPlaybackIdx >= 0 && previousPlaybackIdx < _allBookCues.length
        ? _allBookCues[previousPlaybackIdx]
        : null;
    final bool sameList =
        identical(cues, _allBookCuesSource) &&
        cues.length == _allBookCuesSourceLength;
    if (!sameList) {
      final List<AudioCue> copy = List<AudioCue>.from(cues);
      final Map<int, int> rebuilt = <int, int>{};
      for (int i = 0; i < copy.length; i++) {
        final int? id = copy[i].id;
        if (id != null) rebuilt[id] = i;
      }
      _allBookCues = copy;
      _allBookCueIdToIndex = rebuilt;
      _allBookCuesSource = cues;
      _allBookCuesSourceLength = cues.length;
    }
    if (playbackCue == null) {
      _playbackAllBookIdx = -1;
    } else if (playbackCue.id != null) {
      _playbackAllBookIdx = _allBookCueIdToIndex[playbackCue.id] ?? -1;
    } else {
      _playbackAllBookIdx = _allBookCues.indexWhere(
        (AudioCue c) => AudiobookCueIndex.isSameCue(c, playbackCue),
      );
    }
  }

  // ── 位置 tick ───────────────────────────────────────────────────────────────

  /// 一个位置 tick（平台位置流每 125 ms 一次，及换列表 / 改延迟 / 落地回执时的即时
  /// 重算）。阶段决定这个位置可不可信；可信才落库、推进当前句、判跨章。
  void tick(int posMs, {bool forceNotify = false}) {
    final AudioPositionPhase phase = _position;
    switch (phase) {
      case ExplicitSeekPending():
        // 暂停态：跳句已把目标句写成权威当前句，`seek(index:)` 仍会吐瞬态（旧位置 /
        // 0 / 旧章首），「位置 ≥ 目标 − 容差」会把前向 seek 停在本句末尾、后向 seek
        // 的旧位置误判成已到位，覆盖回旧句。暂停时一律挡住，等播放后首帧真到位。
        if (!_facts.playing) return;
        // BUG-3798：只认 seek **之后**产生的位置。
        if (phase.platformOp != null) return;
        if (!reachedExplicitSeekTarget(
          currentFileIndex: _facts.fileIndex,
          posMs: posMs,
          targetFileIndex: phase.fileIndex,
          targetMs: phase.positionMs,
        )) {
          return;
        }
        _position = const PositionSettled();
      case ActivationRestorePending():
        switch (classifyActivationTick(
          platformLoading: _facts.platformLoading,
          durationMs: _facts.durationMs,
          currentFileIndex: _facts.fileIndex,
          posMs: posMs,
          targetFileIndex: phase.fileIndex,
          targetMs: phase.positionMs,
        )) {
          case ActivationRestoreTick.transient:
            return;
          case ActivationRestoreTick.unreachable:
            // HBK-AUDIT-036：越界存档由平台按真实时长落到文件末尾，这里只解除挡板。
            _position = const PositionSettled();
          case ActivationRestoreTick.landed:
            if (_facts.fileIndex > phase.fileIndex ||
                posMs >= phase.positionMs + kActivationSettleProgressMs) {
              _position = const PositionSettled();
            }
        }
      case PositionSettled():
      case SupersededSeekAwaitingPlatform():
        break;
    }
    // 位置落库在跨章冻结之前（对齐 Sasayaki tick）：跨章 await 几秒内杀进程不丢进度。
    _emit(const SavePlaybackPosition());
    final CueOncePreview? cueOnce = _cueOnce;
    if (cueOnce != null && posMs >= cueOnce.stopAtMs) {
      _cueOnce = null;
      _emit(const PauseMainPlayer());
      final ({int fileIndex, int positionMs})? returnTo = cueOnce.returnTo;
      if (returnTo != null) {
        notePlaybackJump();
        _emit(
          SeekMainPlayer(
            fileIndex: returnTo.fileIndex,
            positionMs: returnTo.positionMs,
          ),
        );
      }
      _notifyCueListeners();
      return;
    }
    // 文字领读：播到本屏末句句末就停，这一 tick 不推进到下一句。
    if (_textLeadsPageStopTick(posMs)) return;
    // BUG-3777 R1：播放所在句照常推进（歌词层用它），跨章期间换句也要通知。
    final bool playbackCueChanged = _trackPlaybackCue(posMs);
    if (_section is CrossChapterPending) {
      if (playbackCueChanged) _notifyCueListeners();
      return;
    }
    if (_chapterCues.isEmpty) return;
    final int audioFileIndex = _facts.fileIndex;
    final List<AudioCue> fileCues = AudiobookCueIndex.cuesOfFile(
      _chapterCues,
      audioFileIndex,
    );
    if (fileCues.isEmpty) return;
    final int effectiveMs = _effectiveMs(posMs);
    final int idx = JsonAlignmentParser.findCueIndex(
      cues: fileCues,
      positionMs: effectiveMs,
    );
    // 分页「读到页边就翻」：句内到点就翻页（在换句判断之前看）。
    _maybeFireCueEdgeWatch(
      hitCue: idx >= 0 ? fileCues[idx] : null,
      audioFileIndex: audioFileIndex,
      effectiveMs: effectiveMs,
    );
    // 显示句与正文高亮分开记：gap 里高亮保持上一句，显示句已是下一句（novel-15）。
    final AudioCue? display = idx >= 0
        ? fileCues[idx]
        : AudiobookCueIndex.displayCueFor(
            cues: fileCues,
            effectiveMs: effectiveMs,
          );
    final AudioCue? previousDisplay = _lastDisplayCue;
    final bool displayChanged =
        display != null &&
        (previousDisplay == null ||
            !AudiobookCueIndex.isSameCue(previousDisplay, display));
    _lastDisplayCue = display;
    if (idx < 0) {
      if (displayChanged) _emit(const FireDisplayCueChanged());
      return;
    }
    final AudioCue cue = fileCues[idx];
    final int chapterIdx = _chapterCues.indexOf(cue);
    if (chapterIdx == _currentCueIndex) {
      // cue 未变但正文章可能仍不同步（BUG-069）：跳句预置了当前句、但当时的跨章被
      // 「没按过播放」等守卫挡下。正在跟随播放（非单句试听）时补一次跨章检查；暂停态
      // 不补，免得覆盖用户手动翻页。
      if (_facts.playing && _cueOnce == null) {
        _maybeRequestCrossChapter(cue);
      }
      if (forceNotify) {
        _notifyCueListeners();
      } else if (displayChanged) {
        _emit(const FireDisplayCueChanged());
      }
      return;
    }
    _releaseUserHold();
    _currentCueIndex = chapterIdx;
    _currentCue = cue;
    _maybeRequestCrossChapter(cue);
    _notifyCueListeners();
  }

  bool _trackPlaybackCue(int posMs) {
    if (_allBookCues.isEmpty) return false;
    final int idx = AudiobookCueIndex.allBookIndexAt(
      cues: _allBookCues,
      audioFileIndex: _facts.fileIndex,
      effectiveMs: _effectiveMs(posMs),
    );
    if (idx < 0 || idx == _playbackAllBookIdx) return false;
    _playbackAllBookIdx = idx;
    return true;
  }

  // ── 句内时刻观察 ────────────────────────────────────────────────────────────

  void setCueEdgeWatch(CueEdgeWatch watch) {
    _cueEdgeWatch = watch;
  }

  void clearCueEdgeWatch() {
    _cueEdgeWatch = null;
  }

  void _maybeFireCueEdgeWatch({
    required AudioCue? hitCue,
    required int audioFileIndex,
    required int effectiveMs,
  }) {
    final CueEdgeWatch? watch = _cueEdgeWatch;
    if (watch == null) return;
    final CueEdgeWatchEvent event = cueEdgeWatchEvent(
      watch: watch,
      currentCue: _currentCue,
      hitCue: hitCue,
      audioFileIndex: audioFileIndex,
      effectiveMs: effectiveMs,
      playing: _facts.playing,
      isSameCue: AudiobookCueIndex.isSameCue,
    );
    if (event == CueEdgeWatchEvent.none) return;
    _cueEdgeWatch = null;
    _emit(FireCueEdgeWatch(watch, event));
  }

  // ── 跨章 ────────────────────────────────────────────────────────────────────

  /// 当前句属于别的章时请 reader 跳章，并进入 [CrossChapterPending]。判定参照系是
  /// reader 实际挂载的章（[AudiobookPlayerFacts.readerSection]），不是上一句的章。
  /// 解不出章的 cue（SMIL / JSON 路径）没有跨章概念；章尾未匹配 cue 按播放邻居判定。
  void _maybeRequestCrossChapter(
    AudioCue? cue, {
    bool bypassPlayGuard = false,
  }) {
    if (_readerDetached) return;
    if (_section is CrossChapterPending) return;
    if (_ownership is CallerPositionsReader) return;
    if (cue == null) return;
    // 文字领读：音频还在显示的这一屏时，被动播放不替用户翻章。
    if (textLeads && !bypassPlayGuard && !_textLeadsAudioLeftPage(cue)) return;
    final ReaderOwnership owner = _ownership;
    if (!bypassPlayGuard &&
        owner is UserHoldsReaderOnCue &&
        AudiobookCueIndex.isSameCue(owner.cue, cue)) {
      return;
    }
    final SubtitleRematchFragment? frag = SubtitleRematchCodec.tryDecode(
      cue.textFragmentId,
    );
    final int currentSec = _facts.readerSection;
    final int cueSec;
    if (frag != null) {
      cueSec = frag.sectionIndex;
    } else {
      cueSec = AudiobookCueIndex.unmatchedCueCrossChapterTarget(
        playbackOrderedCues: _chapterCues,
        cue: cue,
        currentSec: currentSec,
      );
      if (cueSec < 0) return;
    }
    if (!shouldFollowAudioAcrossChapter(
      cueSec: cueSec,
      currentSec: currentSec,
      followAudio: _effectiveFollowAudio,
      hasPlayedOnce: _hasPlayedOnce,
      bypassPlayGuard: bypassPlayGuard,
    )) {
      return;
    }
    _section = const CrossChapterPending();
    // 跨章期间歌词层只认这之后的真实 tick。
    _playbackAllBookIdx = -1;
    // 跨章落地本身就把正文定到这一句（reader 按这一句的锚点落章），本次事件登记的
    // 一次性 reveal（显式跳句 / 强制对齐）到此为止，不留到落地后的某次通知。
    _oneShotReveal = null;
    _emit(RequestCrossChapter(cueSec));
  }

  /// reader 自己持住跨章守卫（途经纯图片章的多步停留序列，TODO-1037）。
  void holdChapterTransition() {
    if (_section is! CrossChapterPending) {
      _section = const CrossChapterPending();
    }
    _playbackAllBookIdx = -1;
  }

  /// reader 的图片章停留序列开始：跨章守卫归序列所有（[CrossChapterPending.imageSequence]）。
  void beginImageChapterSequence() {
    final ReaderSectionPhase section = _section;
    _section = section is CrossChapterPending
        ? section.copyWith(imageSequence: true)
        : const CrossChapterPending(imageSequence: true);
  }

  /// 序列收尾：守卫交还普通跨章守卫，由落到目标章的那次落地回执放掉。
  void endImageChapterSequence() {
    final ReaderSectionPhase section = _section;
    if (section is CrossChapterPending && section.imageSequence) {
      _section = section.copyWith(imageSequence: false);
    }
  }

  /// 「放掉跨章守卫」类事件（单章导航取消 / 中止、手动导航、歌词脱开）：图片章停留
  /// 序列持有的守卫不放——序列自己的每一步导航都会走取消（非手动的 `_navigateToChapter`），
  /// 放了它中间章的落地回执就会重算并一步跳过剩余插图章（TODO-1037）。
  void _releaseSectionGuard() {
    if (imageChapterSequenceActive) return;
    _section = const ReaderSectionSettled();
  }

  /// 面板「章节」tab 组合操作的第一步（BUG-3798）：调用方接着手动跳章、再跳句
  /// （`callerPositionsReader: true`）。
  void holdCrossChapterUntilCallerSeek() {
    _ownership = const CallerPositionsReader();
  }

  /// reader 跨章导航落地（成功或失败都必须调）：放守卫，用当前位置重算并通知。
  void notifySectionRestoreCompleted({required bool success}) {
    // TODO-1037：图片章停留序列的中间章载入不是序列终点，保持守卫不放、不重算。
    if (imageChapterSequenceActive) return;
    final ReaderSectionPhase section = _section;
    final bool recheck =
        section is CrossChapterPending && section.recheckOnReceipt;
    _section = const ReaderSectionSettled();
    // BUG-3798：显式 seek 的平台操作还没返回时位置是 seek 前的，按位置重算会解析出
    // 旧句、把刚落到新章的 reader 拽回去。跨章只按本次 seek 的目标句判。
    if (platformSeekPending) {
      final AudioPositionPhase phase = _position;
      final AudioCue? target = phase is ExplicitSeekPending
          ? phase.targetCue
          : null;
      if (target != null) _maybeRequestCrossChapter(target);
      if (success) _notifyCueListeners();
      return;
    }
    // 平台已返回：章节落地是上下文边界，复位显式 seek 抑制窗（W-2）。
    _clearExplicitSeekSuppression();
    tick(_facts.positionMs, forceNotify: success);
    // 守卫期间被挡下的跳句跨章判定在这里补上。
    if (recheck) _maybeRequestCrossChapter(_currentCue);
  }

  /// reader 放弃这次跨章（非手动换章 / 目标无效 / 离开 reader）：放掉跨章守卫（连同
  /// 它登记的补判）。图片章停留序列在途时不放序列的守卫。
  void cancelChapterTransition() => _releaseSectionGuard();

  /// reader 的跨章导航中止（装载抛错 / 等待超时，BUG-2529）：那条落地回执永远不会来，
  /// 不放守卫的话当前句永久冻结。图片章停留序列在途时不放序列的守卫。
  void abortChapterTransition() => _releaseSectionGuard();

  /// reader 的目录 / 链接 / 搜索 / 书签 / 翻页跳转：用户手动选的章保持可见，直到音频
  /// 换到别的句或用户要求重新跟随；同时取代在途显式 seek 的 tick 抑制（BUG-903）。
  /// 插图停留窗口内的手动翻页记下来：到点恢复时不把正文拽回音频（BUG-890）。
  void noteManualReaderNavigation() {
    _releaseSectionGuard();
    if (_ownership is! CallerPositionsReader) {
      final AudioCue? cue = _currentCue;
      _ownership = cue == null
          ? const AudioLeadsReader()
          : UserHoldsReaderOnCue(cue);
    }
    final ImageDwellPhase dwell = _dwell;
    if (dwell is InlineImageDwell) {
      _dwell = InlineImageDwell(token: dwell.token, readerMovedAway: true);
    }
    // 片段期间推迟的「恢复时拉回正文」同样让位给用户手翻（与 BUG-890 同一语义）。
    final ClipPreviewPhase clip = _clip;
    if (clip is ClipPreview && clip.snapReaderAfter) {
      _clip = ClipPreview(
        token: clip.token,
        resumeMainAfter: clip.resumeMainAfter,
      );
    }
    _clearExplicitSeekSuppression();
  }

  /// 手动导航护栏交还音频（面板组合操作的持有不受影响）。
  void _releaseUserHold() {
    if (_ownership is UserHoldsReaderOnCue) {
      _ownership = const AudioLeadsReader();
    }
  }

  /// 进入 / 退出歌词模式。脱开时放掉为正文竖起的跨章守卫与一次性 reveal——它们等的是
  /// 正文的落地回执，脱开后不会再有消费者（图片章停留序列在途时守卫归序列）。
  void setReaderDetached(bool value) {
    if (_readerDetached == value) return;
    _readerDetached = value;
    _applyTextLeadsInputs(requested: _textLeads is! TextLeadsNotRequested);
    if (value) _releaseSectionGuard();
  }

  // ── 视口 reveal ─────────────────────────────────────────────────────────────

  /// 被动跟随时高亮要不要把当前句滚进视口：跟随开（且正文面在场）、按过播放、正在
  /// 播、非单句试听。文字领读时只在「音频不在显示的这一屏」时为真。暂停态不拽视口
  /// （BUG-2961 / BUG-2781）。一次性的显式跳句 / 强制对齐不在这里，随通知发出
  /// （[NotifyCueListeners.reveal]）。
  bool get shouldRevealCurrentCue =>
      _effectiveFollowAudio &&
      (!textLeads || _textLeadsAudioLeftPage(_currentCue)) &&
      _hasPlayedOnce &&
      _facts.playing &&
      _cueOnce == null;

  /// 不带一次性登记时的 reveal（被动跟读或不动）：协调器之外的通知（播放态翻转等）
  /// 也按它回答。
  RevealDecision get passiveRevealDecision =>
      shouldRevealCurrentCue ? const PassiveReveal() : const NoReveal();

  /// 发一次当前句通知，带上这一次的 [RevealDecision] 并清掉一次性登记。
  void _notifyCueListeners() {
    final OneShotReveal? once = _oneShotReveal;
    _oneShotReveal = null;
    _emit(NotifyCueListeners(_revealDecisionFor(once)));
  }

  RevealDecision _revealDecisionFor(OneShotReveal? once) {
    switch (once) {
      case ForceReveal():
        return once;
      case NavigationReveal(:final AudioCue cue):
        // 显式跳句的那一次：当前句就是那一句、且正文跟随开着才放行。
        final AudioCue? current = _currentCue;
        if (_effectiveFollowAudio &&
            current != null &&
            AudiobookCueIndex.isSameCue(cue, current)) {
          return once;
        }
        return passiveRevealDecision;
      case null:
        return passiveRevealDecision;
    }
  }

  /// 把正文强制对齐到音频所在句（打开跟随 / 用户手翻后要回去 / 插图停留结束）：跨章
  /// 请跳章（落地本身定到这一句），同章通知并带一次 [ForceReveal]。跨章在飞时幂等
  /// 返回。
  void snapReaderToAudio() {
    if (_section is CrossChapterPending) return;
    final AudioCue? cue = _currentCue;
    if (cue == null) return;
    _releaseUserHold();
    _oneShotReveal = const ForceReveal();
    _maybeRequestCrossChapter(cue, bypassPlayGuard: true);
    if (_section is CrossChapterPending) return;
    _notifyCueListeners();
  }

  /// 按「跟随音频」意图重新投影视口（回前台 / 跨章重锚落定后），不改播放状态、不带
  /// 强制 reveal；只在被动跟随本就会 reveal 时生效，并尊重手动导航（BUG-2961）。
  void resyncReaderToAudio() {
    if (!shouldRevealCurrentCue) return;
    if (_ownership is! AudioLeadsReader) return;
    if (_section is CrossChapterPending) return;
    final AudioCue? cue = _currentCue;
    if (cue == null) return;
    _maybeRequestCrossChapter(cue, bypassPlayGuard: true);
    if (_section is CrossChapterPending) return;
    _notifyCueListeners();
  }

  /// 跟随开关翻转（调用方已改好 [AudiobookPlayerFacts.followAudio]）：重算文字领读，
  /// 打开时把正文拉回音频。
  void onFollowAudioChanged(bool value) {
    _applyTextLeadsInputs(requested: _textLeads is! TextLeadsNotRequested);
    if (value) snapReaderToAudio();
  }

  // ── 插图停留 ────────────────────────────────────────────────────────────────

  /// reader 可见性变化（App 生命周期）。变不可见时在途停留立即结束并恢复播放。
  void onReaderVisibilityChanged(bool visible) {
    if (_readerVisible == visible) return;
    _readerVisible = visible;
    if (visible || _dwell is NoImageDwell) return;
    _endImageDwell();
    _resumeMainPlayer();
    _notifyCueListeners();
  }

  /// 同一章 DOM 里音频跨过插图（reader 调用，不等待）：暂停 [dwellSeconds] 秒后自
  /// 恢复。停留关（0）、没在播（用户自己暂停的不再二次接管）、看不见时不停留。
  void onInlineImageReached({required int dwellSeconds}) {
    if (dwellSeconds <= 0 || !_facts.playing || !_readerVisible) return;
    _endImageDwell();
    final int token = ++_dwellSeq;
    _dwell = InlineImageDwell(token: token);
    _emit(const PauseMainPlayer());
    _emit(ArmImageDwellTimer(Duration(seconds: dwellSeconds), token));
    _notifyCueListeners();
  }

  /// 跨章途经整章插图的一次停留（TODO-1037，reader 等它结束）：暂停并排计时器。
  /// 返回停留编号；不停留（停留关 / 看不见）返回 null，调用方直接继续。进来时通常
  /// 正在跟随播放，不照搬 [onInlineImageReached] 的「没在播不停留」——那条防的是
  /// 用户已手动暂停，这里是序列主动停。上一轮在途停留被本轮作废（会先发
  /// [ReleaseImageChapterDwell] 放行它的等待方）。
  int? beginImageChapterDwell({required int dwellSeconds}) {
    if (dwellSeconds <= 0 || !_readerVisible) return null;
    _endImageDwell();
    final int token = ++_dwellSeq;
    _dwell = ImageChapterDwell(token: token);
    if (_facts.playing) _emit(const PauseMainPlayer());
    _emit(ArmImageDwellTimer(Duration(seconds: dwellSeconds), token));
    _notifyCueListeners();
    return token;
  }

  /// [ArmImageDwellTimer] 到点。编号对不上（停留已被作废 / 被新一轮取代）时什么都
  /// 不做——作废的停留绝不恢复播放。
  void onImageDwellTimerFired(int token) {
    final ImageDwellPhase dwell = _dwell;
    switch (dwell) {
      case InlineImageDwell(token: final int t, :final bool readerMovedAway)
          when t == token:
        _dwell = const NoImageDwell();
        if (_facts.playing) return;
        // 暂停时视口停在插图上；恢复后把正文拉回当前句（插图后那句）。用户在窗口内
        // 已手动翻走（BUG-890）就不拽——手动导航护栏让跟随在音频换句时自然接管。
        // 拉回跟着真正的恢复走：片段在播时两步一起推迟到片段结束。
        _resumeMainPlayer(snapReader: !readerMovedAway);
      case ImageChapterDwell(token: final int t) when t == token:
        _dwell = const NoImageDwell();
        _emit(const ReleaseImageChapterDwell());
        _resumeMainPlayer();
        _notifyCueListeners();
      case NoImageDwell():
      case InlineImageDwell():
      case ImageChapterDwell():
        break;
    }
  }

  /// 作废在途停留（新一轮 / 播放 / 暂停 / 换书 / 停止 / 销毁 / 变不可见）：先把阶段
  /// 置空（之后到点的旧计时器编号对不上），再撤计时器、放行整章停留的等待方。放行后
  /// 等待方只收尾返回，不恢复播放（TODO-2389）。
  void _endImageDwell() {
    final ImageDwellPhase dwell = _dwell;
    _dwell = const NoImageDwell();
    switch (dwell) {
      case NoImageDwell():
        return;
      case InlineImageDwell():
        _emit(const CancelImageDwellTimer());
      case ImageChapterDwell():
        _emit(const CancelImageDwellTimer());
        _emit(const ReleaseImageChapterDwell());
    }
  }

  /// 状态机恢复主播放器的唯一出口：片段在播时不压着片段起播，只记成「片段结束后
  /// 恢复」（[snapReader] 一并推迟）；否则主播放器没在播就发 [ResumeMainPlayer]，
  /// [snapReader] 时随即把正文拉回当前句。
  void _resumeMainPlayer({bool snapReader = false}) {
    switch (_clip) {
      case ClipPreview(:final int token, :final bool snapReaderAfter):
        _clip = ClipPreview(
          token: token,
          resumeMainAfter: true,
          snapReaderAfter: snapReaderAfter || snapReader,
        );
      case NoClipPreview():
        if (!_facts.playing) _emit(const ResumeMainPlayer());
        if (snapReader) snapReaderToAudio();
    }
  }

  // ── 片段试听 ────────────────────────────────────────────────────────────────

  /// 起一段片段试听（含片段换片段）：主播放器在播就暂停、片段结束后恢复（上一段已记
  /// 的恢复意图沿用）。在途插图停留按「用户暂停」作废——主播放器此刻本就停着，片段
  /// 结束不恢复，到点的旧计时器编号对不上什么都不做。返回这一段的编号，收尾时交给
  /// [endClipPreview]。
  int beginClipPreview() {
    final ClipPreviewPhase previous = _clip;
    final bool resumeAfter =
        _facts.playing || (previous is ClipPreview && previous.resumeMainAfter);
    final bool snapAfter = previous is ClipPreview && previous.snapReaderAfter;
    _endImageDwell();
    final int token = ++_clipSeq;
    _clip = ClipPreview(
      token: token,
      resumeMainAfter: resumeAfter,
      snapReaderAfter: snapAfter,
    );
    if (_facts.playing) _emit(const PauseMainPlayer());
    return token;
  }

  /// 编号为 [token] 的片段结束（播到终点 / 被停）。编号对不上（已被新片段取代 / 已
  /// 停播）什么都不做。[resumeMain] 为假（制卡对话框里停试听）时只结束、不恢复主
  /// 播放器。
  void endClipPreview(int token, {required bool resumeMain}) {
    final ClipPreviewPhase clip = _clip;
    if (clip is! ClipPreview || clip.token != token) return;
    _clip = const NoClipPreview();
    if (resumeMain && clip.resumeMainAfter) {
      _resumeMainPlayer(snapReader: clip.snapReaderAfter);
    }
  }

  // ── 文字领读 ────────────────────────────────────────────────────────────────

  /// reader 写入「选了文字领读 && VN 模式」。
  void setTextLeadsRequested(bool value) {
    if (value == (_textLeads is! TextLeadsNotRequested)) return;
    _applyTextLeadsInputs(requested: value);
  }

  /// 文字领读的输入（reader 请求 / 跟随开关 / 歌词脱开）变了：按「是否生效」转移。
  /// 生效状态翻转时通知；刚生效时请 reader 补报一次屏范围。
  void _applyTextLeadsInputs({required bool requested}) {
    final bool wasActive = textLeads;
    final bool active = textLeadsActive(
      requested: requested,
      followAudio: _facts.followAudio,
      lyricsOverlay: _readerDetached,
    );
    if (!requested) {
      _setTextLeads(const TextLeadsNotRequested());
    } else if (!active) {
      _setTextLeads(const TextLeadsSuspended());
    } else if (!wasActive) {
      _setTextLeads(const TextLeadsFollowing());
    }
    if (active == wasActive) return;
    if (active) _emit(const AnnounceTextLeadsActivated());
    _notifyCueListeners();
  }

  /// 文字领读阶段的唯一写口：离开「已排计时器」的阶段时撤掉计时器。
  /// [timerFired]：计时器自己刚到点（[onPageStopTimerFired]），已不在排，不再撤。
  void _setTextLeads(TextLeadsPhase next, {bool timerFired = false}) {
    final TextLeadsPhase previous = _textLeads;
    _textLeads = next;
    if (!timerFired &&
        previous is TextLeadsArmedForPageEnd &&
        previous.timerArmed &&
        !(next is TextLeadsArmedForPageEnd && next.timerArmed)) {
      _emit(const CancelPageStopTimer());
    }
  }

  /// 显式 seek / 销毁：越界判定从下一 tick 重新开始（停在屏末的状态保留）。
  void _disarmPageEnd() {
    final TextLeadsPhase phase = _textLeads;
    if (phase is TextLeadsArmedForPageEnd) {
      _setTextLeads(TextLeadsFollowing(phase.bounds));
    }
  }

  /// 按播放 / 跳句：不再算「停在屏末等续播」。
  void _leavePausedAtPageEnd() {
    final TextLeadsPhase phase = _textLeads;
    if (phase is TextLeadsPausedAtPageEnd) {
      _setTextLeads(TextLeadsFollowing(phase.bounds));
    }
  }

  /// 拖进度 / 停止：越界判定与屏末停播都作废，屏范围保留。
  void _textLeadsBackToFollowing() {
    switch (_textLeads) {
      case TextLeadsArmedForPageEnd(:final TextLeadsPageBounds bounds):
      case TextLeadsPausedAtPageEnd(:final TextLeadsPageBounds bounds):
        _setTextLeads(TextLeadsFollowing(bounds));
      case TextLeadsNotRequested():
      case TextLeadsSuspended():
      case TextLeadsFollowing():
        break;
    }
  }

  /// 文字领读下「音频已不在显示的这一屏」：还没收到屏范围 → 真（照音频领读跟随）；
  /// 显式 seek 在途 → 假（翻屏驱动的跳句已先登记新屏，当前句还是旧屏那句）。
  bool _textLeadsAudioLeftPage(AudioCue? cue) {
    final TextLeadsPageBounds? bounds = _textLeads.bounds;
    if (bounds == null) return true;
    if (_position is ExplicitSeekPending || cue == null) return false;
    return !textLeadsCueOnPage(cue: cue, bounds: bounds);
  }

  /// reader 上报当前屏的句子范围（null = 插图屏，保留上一屏有字处的范围）。返回控制器
  /// 要执行的翻屏决策；null = 不动（不生效 / 同屏重报 / 只登记）。
  TextLeadsPageDecision? onReaderPageBounds(
    TextLeadsPageBounds? bounds, {
    bool adoptOnly = false,
  }) {
    if (!textLeads) return null;
    if (bounds == null) return null;
    final TextLeadsPhase phase = _textLeads;
    if (bounds.sameRangeAs(phase.bounds)) return null;
    final bool pausedAtPageEnd = phase is TextLeadsPausedAtPageEnd;
    // 新范围：越界判定从下一 tick 重新开始；停在屏末等续播的状态跟到新屏。
    _setTextLeads(
      pausedAtPageEnd
          ? TextLeadsPausedAtPageEnd(bounds)
          : TextLeadsFollowing(bounds),
    );
    if (adoptOnly) {
      _notifyCueListeners();
      return null;
    }
    final ({int fileIndex, int positionMs}) at = effectivePosition;
    final TextLeadsPageDecision decision = decideTextLeadsPageChange(
      audioOnPage: textLeadsAudioOnPage(
        fileIndex: at.fileIndex,
        effectiveMs: _effectiveMs(at.positionMs),
        bounds: bounds,
      ),
      pausedAtPageEnd: pausedAtPageEnd,
      playing: _facts.playing,
    );
    switch (decision.action) {
      case TextLeadsPageAction.none:
        return null;
      case TextLeadsPageAction.resumeHere:
        _setTextLeads(TextLeadsFollowing(bounds));
        _hasPlayedOnce = true;
        // 翻屏续播是状态机替用户起播，同样走恢复出口：片段在播时只记成片段后恢复。
        if (_clip is ClipPreview) {
          _resumeMainPlayer();
          return null;
        }
      case TextLeadsPageAction.seekToPageStart:
        _setTextLeads(TextLeadsFollowing(bounds));
        if (decision.play && _clip is ClipPreview) {
          // 位置照挪到屏首，起播记成片段后恢复。
          _hasPlayedOnce = true;
          _resumeMainPlayer();
          return const TextLeadsPageDecision(
            TextLeadsPageAction.seekToPageStart,
          );
        }
    }
    return decision;
  }

  /// 屏末停播判定（每个位置 tick 一次）。返回 true = 已停播，本 tick 不再推进 cue。
  bool textLeadsPageStopTick(int posMs) => _textLeadsPageStopTick(posMs);

  bool _textLeadsPageStopTick(int posMs) {
    final TextLeadsPhase phase = _textLeads;
    final TextLeadsPageBounds? bounds = phase.bounds;
    if (!textLeads || bounds == null || !_facts.playing || _cueOnce != null) {
      return false;
    }
    final int fileIndex = _facts.fileIndex;
    final int effectiveMs = _effectiveMs(posMs);
    final bool past = textLeadsPastPageEnd(
      fileIndex: fileIndex,
      effectiveMs: effectiveMs,
      last: bounds.last,
    );
    if (!past) {
      if (!textLeadsAudioOnPage(
        fileIndex: fileIndex,
        effectiveMs: effectiveMs,
        bounds: bounds,
      )) {
        _setTextLeads(TextLeadsFollowing(bounds));
        return false;
      }
      // 正在播且在屏内：不再是「停在屏末」（哪条起播路径都一样）。
      final bool timerArmed =
          phase is TextLeadsArmedForPageEnd && phase.timerArmed;
      _setTextLeads(TextLeadsArmedForPageEnd(bounds, timerArmed: timerArmed));
      _armPageStopTimer(fileIndex, effectiveMs, bounds);
      return false;
    }
    // 屏末停播只认「从屏内播到屏末」这一次越过（上一 tick 还在屏内）。
    if (phase is! TextLeadsArmedForPageEnd) return false;
    _stopAtPageEnd(bounds);
    return true;
  }

  /// 剩余不到两个轮询周期时按剩余时长（换算播放速度）排一次精确停播：位置轮询每
  /// 125 ms 一次，单靠轮询会漏出最多一个周期的下一句开头。
  void _armPageStopTimer(
    int fileIndex,
    int effectiveMs,
    TextLeadsPageBounds bounds,
  ) {
    final TextLeadsPhase phase = _textLeads;
    if (phase is! TextLeadsArmedForPageEnd || phase.timerArmed) return;
    if (fileIndex != bounds.last.audioFileIndex) return;
    final int remainingMediaMs = bounds.last.endMs - effectiveMs;
    if (remainingMediaMs > _positionPollPeriod.inMilliseconds * 2) return;
    final double speed = _facts.speed <= 0 ? 1.0 : _facts.speed;
    final int wallMs = (remainingMediaMs / speed).ceil().clamp(0, 1 << 20);
    _setTextLeads(TextLeadsArmedForPageEnd(bounds, timerArmed: true));
    _emit(ArmPageStopTimer(Duration(milliseconds: wallMs), bounds));
  }

  /// [ArmPageStopTimer] 到点。计时期间范围换了 / 被 seek / 被暂停（计时器已撤、阶段
  /// 已离开）：以当前阶段为准。
  void onPageStopTimerFired(TextLeadsPageBounds bounds) {
    final TextLeadsPhase phase = _textLeads;
    if (phase is! TextLeadsArmedForPageEnd ||
        !phase.timerArmed ||
        !identical(phase.bounds, bounds)) {
      return;
    }
    // 计时器已自己到点，不再撤它：落成「未排计时器」。
    _setTextLeads(TextLeadsArmedForPageEnd(bounds), timerFired: true);
    if (!_facts.playing) return;
    _stopAtPageEnd(bounds);
  }

  void _stopAtPageEnd(TextLeadsPageBounds bounds) {
    _setTextLeads(TextLeadsPausedAtPageEnd(bounds));
    _emit(const PauseMainPlayer());
    _emit(const SavePlaybackPosition(force: true));
    _notifyCueListeners();
  }

  // ── 只读投影 ────────────────────────────────────────────────────────────────

  /// 当前句在整书列表里的下标（-1 = 未匹配）。
  int get allBookCueIdx {
    final AudioCue? cue = _currentCue;
    if (cue == null || _allBookCues.isEmpty) return -1;
    final int? id = cue.id;
    if (id != null) return _allBookCueIdToIndex[id] ?? -1;
    return AudiobookCueIndex.allBookCueIndex(
      allBookCues: _allBookCues,
      currentCue: cue,
    );
  }

  /// 按播放器位置实时重算的整书句（不依赖 tick 填的 [currentCue]，BUG-872）。
  AudioCue? cueAtCurrentPositionInBook() {
    if (_allBookCues.isEmpty) return _currentCue;
    final ({int fileIndex, int positionMs}) at = effectivePosition;
    final int idx = AudiobookCueIndex.allBookIndexAt(
      cues: _allBookCues,
      audioFileIndex: at.fileIndex,
      effectiveMs: _effectiveMs(at.positionMs),
    );
    return idx >= 0 ? _allBookCues[idx] : _currentCue;
  }

  /// [allBookCueIdx] 的位置驱动变体（歌词入场 / 恢复一次性锚定用）。
  int get allBookCueIdxAtPosition {
    final AudioCue? cue = cueAtCurrentPositionInBook();
    if (cue == null || _allBookCues.isEmpty) return -1;
    final int? id = cue.id;
    if (id != null) return _allBookCueIdToIndex[id] ?? -1;
    return AudiobookCueIndex.allBookCueIndex(
      allBookCues: _allBookCues,
      currentCue: cue,
    );
  }

  /// 歌词层当前行：平时与正文跟随句同源；跨章过渡期间正文跟随句冻结，改用按 tick
  /// 推进的播放所在句（BUG-3777 R1）。
  int get lyricsCueAllBookIdx {
    final int playing = _playbackAllBookIdx;
    if (_section is CrossChapterPending &&
        playing >= 0 &&
        playing < _allBookCues.length) {
      return playing;
    }
    final int idx = allBookCueIdx;
    return idx >= 0 ? idx : allBookCueIdxAtPosition;
  }

  /// 显示面（悬浮字幕 / 媒体通知副标题 / 迷你条）的当前句，见
  /// [AudiobookCueIndex.displayCueFor]。无 cue 数据时回退到 [currentCue]。
  AudioCue? get displayCue {
    final ({int fileIndex, int positionMs}) at = effectivePosition;
    final List<AudioCue> fileCues = AudiobookCueIndex.cuesOfFile(
      _chapterCues,
      at.fileIndex,
    );
    if (fileCues.isEmpty) return _currentCue;
    return AudiobookCueIndex.displayCueFor(
      cues: fileCues,
      effectiveMs: _effectiveMs(at.positionMs),
    );
  }
}
