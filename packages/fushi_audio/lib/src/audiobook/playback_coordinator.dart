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
/// * 文字领读（屏范围、播到屏末停）与一次性 reveal 登记。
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
final class NotifyCueListeners extends PlaybackCommand {
  const NotifyCueListeners();

  @override
  bool operator ==(Object other) => other is NotifyCueListeners;

  @override
  int get hashCode => (NotifyCueListeners).hashCode;

  @override
  String toString() => 'NotifyCueListeners()';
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
final class CrossChapterPending extends ReaderSectionPhase {
  const CrossChapterPending({this.recheckOnReceipt = false});

  final bool recheckOnReceipt;

  @override
  String toString() => 'CrossChapterPending(recheck: $recheckOnReceipt)';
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

  /// reader 正在走「跨章途经纯图片章」的多步停留序列（TODO-1037）：中间章的落地回执
  /// 不是序列终点，不放守卫、不重算；序列在途时单章导航中止也不放序列的守卫。
  bool _imageChapterSequenceActive = false;

  /// 正文面脱开（歌词模式）：正文不跟随音频，不发跨章、不拽正文视口。
  bool _readerDetached = false;
  bool get readerDetached => _readerDetached;

  bool get _effectiveFollowAudio => _facts.followAudio && !_readerDetached;

  // ── reveal 登记 ─────────────────────────────────────────────────────────────

  /// 对齐 Sasayaki `hasPlayedOnce`：首次播放之前不允许跨章自动翻页（打开书 / 恢复
  /// 位置时 cue 与 reader 当前章不一致是常态）。换书复位。
  bool _hasPlayedOnce = false;
  bool get hasPlayedOnce => _hasPlayedOnce;

  /// [snapReaderToAudio] 的一次性强制 reveal（越过「按过播放」与暂停）。
  bool _forceReveal = false;

  /// 显式跳句落定的目标句：暂停中也让视口跟过去一次（反馈 yk2XDOGh-H）。尊重跟随开关。
  AudioCue? _navigationRevealCue;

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

  // ── 文字领读 ────────────────────────────────────────────────────────────────

  bool _textLeadsRequested = false;
  bool _textLeadsWasActive = false;
  TextLeadsPageBounds? _pageBounds;
  bool _pausedAtPageEnd = false;

  /// 屏末停播只认「从屏内播到屏末」这一次越过：上一 tick 还在屏内才置真，显式 seek /
  /// 新范围上报都复位。
  bool _pageEndCrossArmed = false;
  bool _pageStopTimerArmed = false;

  TextLeadsPageBounds? get pageBounds => _pageBounds;
  bool get pausedAtPageEnd => _pausedAtPageEnd;

  /// 文字领读此刻是否生效：reader 条件 + 跟随开着 + 不在歌词模式。
  bool get textLeads => textLeadsActive(
    requested: _textLeadsRequested,
    followAudio: _facts.followAudio,
    lyricsOverlay: _readerDetached,
  );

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
    _pageBounds = null;
    _pausedAtPageEnd = false;
    _resetTextLeadsCrossing();
    _onTextLeadsInputsChanged();
    _hasPlayedOnce = false;
    _forceReveal = false;
    _navigationRevealCue = null;
    _section = const ReaderSectionSettled();
    if (_ownership is CallerPositionsReader) {
      _ownership = const AudioLeadsReader();
    }
    _position = const PositionSettled();
    _imageChapterSequenceActive = false;
  }

  /// 停播 / 销毁：平台不会再回在途的 seek，屏末停播状态作废。
  void onStopped() {
    _pausedAtPageEnd = false;
    _resetTextLeadsCrossing();
    abandonUnansweredSeek();
  }

  /// 销毁：撤掉句内观察与计时器。
  void onDisposed() {
    _cueEdgeWatch = null;
    _resetTextLeadsCrossing();
    abandonUnansweredSeek();
  }

  // ── 播放意图 ────────────────────────────────────────────────────────────────

  /// 用户按播放（播放条 / 锁屏 / 耳机）。首次播放之后才允许跨章自动翻页；手动导航
  /// 护栏交还音频；文字领读停在屏末时按播放 = 接着往下播。
  void onPlayRequested() {
    _hasPlayedOnce = true;
    _releaseUserHold();
    _pausedAtPageEnd = false;
  }

  /// 不经 [onPlayRequested] 的起播（从本句连续播放、文字领读翻屏续播）。
  void markPlayedOnce() {
    _hasPlayedOnce = true;
  }

  /// 用户暂停：不再算「停在屏末等续播」，撤掉精确停播计时器。
  void onUserPause() {
    _pausedAtPageEnd = false;
    _cancelPageStopTimer();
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
    _pausedAtPageEnd = false;
    _resetTextLeadsCrossing();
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
    _resetTextLeadsCrossing();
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
    _navigationRevealCue = null;
    _ownership = callerPositionsReader
        ? UserHoldsReaderOnCue(cue)
        : const AudioLeadsReader();
    _cueOnce = null;
    _pausedAtPageEnd = false;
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
      if (navigationReveal) _navigationRevealCue = cue;
      if (_section is CrossChapterPending) {
        _section = const CrossChapterPending(recheckOnReceipt: true);
      }
      // 显式导航跨章不看「按过播放」：暂停中跳到别章的句子，正文同样跟过去。
      _maybeRequestCrossChapter(cue, bypassPlayGuard: navigationReveal);
      _emit(const NotifyCueListeners());
      return;
    }
    final AudioPositionPhase phase = _position;
    if (phase is ExplicitSeekPending && phase.platformOp == null) {
      _position = const PositionSettled();
    }
    if (navigationReveal) _navigationRevealCue = cue;
    tick(_facts.positionMs);
    // 目标句与当前句相同时 tick 不通知；补一次，让登记当场被消费。
    if (navigationReveal) _emit(const NotifyCueListeners());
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
    _emit(const NotifyCueListeners());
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
    _emit(const NotifyCueListeners());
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
      _emit(const NotifyCueListeners());
      return;
    }
    // 文字领读：播到本屏末句句末就停，这一 tick 不推进到下一句。
    if (_textLeadsPageStopTick(posMs)) return;
    // BUG-3777 R1：播放所在句照常推进（歌词层用它），跨章期间换句也要通知。
    final bool playbackCueChanged = _trackPlaybackCue(posMs);
    if (_section is CrossChapterPending) {
      if (playbackCueChanged) _emit(const NotifyCueListeners());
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
        _emit(const NotifyCueListeners());
      } else if (displayChanged) {
        _emit(const FireDisplayCueChanged());
      }
      return;
    }
    _releaseUserHold();
    _currentCueIndex = chapterIdx;
    _currentCue = cue;
    _maybeRequestCrossChapter(cue);
    _emit(const NotifyCueListeners());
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
    // 跨章落地本身就把正文定到这一句，显式导航的一次性 reveal 到此为止。
    _navigationRevealCue = null;
    _emit(RequestCrossChapter(cueSec));
  }

  /// reader 自己持住跨章守卫（途经纯图片章的多步停留序列，TODO-1037）。
  void holdChapterTransition() {
    if (_section is! CrossChapterPending) {
      _section = const CrossChapterPending();
    }
    _playbackAllBookIdx = -1;
  }

  /// reader 的图片章停留序列开始 / 结束（见 [_imageChapterSequenceActive]）。
  void setImageChapterSequenceActive(bool active) {
    _imageChapterSequenceActive = active;
  }

  /// 面板「章节」tab 组合操作的第一步（BUG-3798）：调用方接着手动跳章、再跳句
  /// （`callerPositionsReader: true`）。
  void holdCrossChapterUntilCallerSeek() {
    _ownership = const CallerPositionsReader();
  }

  /// reader 跨章导航落地（成功或失败都必须调）：放守卫，用当前位置重算并通知。
  void notifySectionRestoreCompleted({required bool success}) {
    // TODO-1037：图片章停留序列的中间章载入不是序列终点，保持守卫不放、不重算。
    if (_imageChapterSequenceActive) return;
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
      if (success) _emit(const NotifyCueListeners());
      return;
    }
    // 平台已返回：章节落地是上下文边界，复位显式 seek 抑制窗（W-2）。
    _clearExplicitSeekSuppression();
    tick(_facts.positionMs, forceNotify: success);
    // 守卫期间被挡下的跳句跨章判定在这里补上。
    if (recheck) _maybeRequestCrossChapter(_currentCue);
  }

  /// 用户手动翻章：放掉跨章守卫（连同它登记的补判）。
  void cancelChapterTransition() {
    _section = const ReaderSectionSettled();
  }

  /// reader 的跨章导航中止（装载抛错 / 等待超时，BUG-2529）：那条落地回执永远不会来，
  /// 不放守卫的话当前句永久冻结。图片章停留序列在途时不放序列的守卫。
  void abortChapterTransition() {
    if (_imageChapterSequenceActive) return;
    _section = const ReaderSectionSettled();
  }

  /// reader 的目录 / 链接 / 搜索 / 书签 / 翻页跳转：用户手动选的章保持可见，直到音频
  /// 换到别的句或用户要求重新跟随；同时取代在途显式 seek 的 tick 抑制（BUG-903）。
  void noteManualReaderNavigation() {
    _section = const ReaderSectionSettled();
    if (_ownership is! CallerPositionsReader) {
      final AudioCue? cue = _currentCue;
      _ownership = cue == null
          ? const AudioLeadsReader()
          : UserHoldsReaderOnCue(cue);
    }
    _navigationRevealCue = null;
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
    _onTextLeadsInputsChanged();
    if (!value) return;
    _navigationRevealCue = null;
    if (!_imageChapterSequenceActive) {
      _section = const ReaderSectionSettled();
    }
  }

  // ── 视口 reveal ─────────────────────────────────────────────────────────────

  /// 被动跟随时高亮要不要把当前句滚进视口：跟随开（且正文面在场）、按过播放、正在
  /// 播、非单句试听。文字领读时只在「音频不在显示的这一屏」时为真。暂停态不拽视口
  /// （BUG-2961 / BUG-2781）；显式跳句的那一次走 [consumeExplicitNavigationReveal]。
  bool get shouldRevealCurrentCue =>
      _effectiveFollowAudio &&
      (!textLeads || _textLeadsAudioLeftPage(_currentCue)) &&
      _hasPlayedOnce &&
      _facts.playing &&
      _cueOnce == null;

  /// 读并清掉 [snapReaderToAudio] 的强制 reveal。
  bool consumeForceReveal() {
    if (!_forceReveal) return false;
    _forceReveal = false;
    return true;
  }

  /// 读并清掉显式跳句的 reveal 登记：当前句就是那一句、且正文跟随开着才为真。
  bool consumeExplicitNavigationReveal() {
    final AudioCue? target = _navigationRevealCue;
    _navigationRevealCue = null;
    if (target == null || !_effectiveFollowAudio) return false;
    final AudioCue? current = _currentCue;
    return current != null && AudiobookCueIndex.isSameCue(target, current);
  }

  /// 把正文强制对齐到音频所在句（打开跟随 / 用户手翻后要回去 / 插图停留结束）：跨章
  /// 请跳章，同章通知并带一次强制 reveal。跨章在飞时幂等返回。
  void snapReaderToAudio() {
    if (_section is CrossChapterPending) return;
    final AudioCue? cue = _currentCue;
    if (cue == null) return;
    _releaseUserHold();
    _forceReveal = true;
    _maybeRequestCrossChapter(cue, bypassPlayGuard: true);
    if (_section is CrossChapterPending) return;
    _emit(const NotifyCueListeners());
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
    _emit(const NotifyCueListeners());
  }

  /// 跟随开关翻转（调用方已改好 [AudiobookPlayerFacts.followAudio]）：重算文字领读，
  /// 打开时把正文拉回音频。
  void onFollowAudioChanged(bool value) {
    _onTextLeadsInputsChanged();
    if (value) snapReaderToAudio();
  }

  // ── 文字领读 ────────────────────────────────────────────────────────────────

  /// reader 写入「选了文字领读 && VN 模式」。
  void setTextLeadsRequested(bool value) {
    if (_textLeadsRequested == value) return;
    _textLeadsRequested = value;
    _onTextLeadsInputsChanged();
  }

  void _onTextLeadsInputsChanged() {
    final bool active = textLeads;
    if (active == _textLeadsWasActive) return;
    _textLeadsWasActive = active;
    if (!active) {
      _pageBounds = null;
      _pausedAtPageEnd = false;
      _resetTextLeadsCrossing();
    } else {
      _emit(const AnnounceTextLeadsActivated());
    }
    _emit(const NotifyCueListeners());
  }

  /// 文字领读下「音频已不在显示的这一屏」：还没收到屏范围 → 真（照音频领读跟随）；
  /// 显式 seek 在途 → 假（翻屏驱动的跳句已先登记新屏，当前句还是旧屏那句）。
  bool _textLeadsAudioLeftPage(AudioCue? cue) {
    final TextLeadsPageBounds? bounds = _pageBounds;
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
    if (bounds.sameRangeAs(_pageBounds)) return null;
    _pageBounds = bounds;
    _resetTextLeadsCrossing();
    if (adoptOnly) {
      _emit(const NotifyCueListeners());
      return null;
    }
    final ({int fileIndex, int positionMs}) at = effectivePosition;
    final TextLeadsPageDecision decision = decideTextLeadsPageChange(
      audioOnPage: textLeadsAudioOnPage(
        fileIndex: at.fileIndex,
        effectiveMs: _effectiveMs(at.positionMs),
        bounds: bounds,
      ),
      pausedAtPageEnd: _pausedAtPageEnd,
      playing: _facts.playing,
    );
    switch (decision.action) {
      case TextLeadsPageAction.none:
        return null;
      case TextLeadsPageAction.resumeHere:
        _pausedAtPageEnd = false;
        _hasPlayedOnce = true;
      case TextLeadsPageAction.seekToPageStart:
        _pausedAtPageEnd = false;
    }
    return decision;
  }

  /// 屏末停播判定（每个位置 tick 一次）。返回 true = 已停播，本 tick 不再推进 cue。
  bool textLeadsPageStopTick(int posMs) => _textLeadsPageStopTick(posMs);

  bool _textLeadsPageStopTick(int posMs) {
    final TextLeadsPageBounds? bounds = _pageBounds;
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
      _pageEndCrossArmed = textLeadsAudioOnPage(
        fileIndex: fileIndex,
        effectiveMs: effectiveMs,
        bounds: bounds,
      );
      if (_pageEndCrossArmed) _armPageStopTimer(fileIndex, effectiveMs, bounds);
      return false;
    }
    if (!_pageEndCrossArmed) return false;
    _stopAtPageEnd();
    return true;
  }

  /// 剩余不到两个轮询周期时按剩余时长（换算播放速度）排一次精确停播。
  void _armPageStopTimer(
    int fileIndex,
    int effectiveMs,
    TextLeadsPageBounds bounds,
  ) {
    if (_pageStopTimerArmed) return;
    if (fileIndex != bounds.last.audioFileIndex) return;
    final int remainingMediaMs = bounds.last.endMs - effectiveMs;
    if (remainingMediaMs > _positionPollPeriod.inMilliseconds * 2) return;
    final double speed = _facts.speed <= 0 ? 1.0 : _facts.speed;
    final int wallMs = (remainingMediaMs / speed).ceil().clamp(0, 1 << 20);
    _pageStopTimerArmed = true;
    _emit(ArmPageStopTimer(Duration(milliseconds: wallMs), bounds));
  }

  /// [ArmPageStopTimer] 到点。计时期间范围换了 / 被 seek / 被暂停：以当前状态为准。
  void onPageStopTimerFired(TextLeadsPageBounds bounds) {
    _pageStopTimerArmed = false;
    if (!identical(_pageBounds, bounds) ||
        !_pageEndCrossArmed ||
        !_facts.playing) {
      return;
    }
    _stopAtPageEnd();
  }

  void _stopAtPageEnd() {
    _cancelPageStopTimer();
    _pageEndCrossArmed = false;
    _pausedAtPageEnd = true;
    _emit(const PauseMainPlayer());
    _emit(const SavePlaybackPosition(force: true));
    _emit(const NotifyCueListeners());
  }

  void _cancelPageStopTimer() {
    if (!_pageStopTimerArmed) return;
    _pageStopTimerArmed = false;
    _emit(const CancelPageStopTimer());
  }

  /// 显式 seek / 新屏范围 / 停止：越界判定从下一 tick 重新开始。
  void _resetTextLeadsCrossing() {
    _pageEndCrossArmed = false;
    _cancelPageStopTimer();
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
