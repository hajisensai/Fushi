import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppLifecycleState;

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/media/audiobook/audiobook_jump_threshold.dart';
import 'package:fushi/src/media/audiobook/linear_shuffle_order.dart';
import 'package:fushi/src/media/audiobook/remote/audiobook_remote_playback.dart';
import 'package:fushi/src/media/range_playback.dart';
import 'package:fushi/src/utils/misc/jump_history.dart' show JumpSource;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:just_audio/just_audio.dart';

/// 有声书播放控制器。
///
/// 职责：
/// - 持有 [AudioPlayer]，管理单文件或多文件播放（[ConcatenatingAudioSource]）；
/// - 每 200 ms 轮询 positionStream，在当前章节 cue 列表中二分定位当前句；
/// - 暴露 [currentCue]、[isPlaying]、[position] 供 UI 订阅；
/// - 提供 play/pause/seek/skipToCue/setSpeed API。
/// 一次 play 激活何时算「结束」：`play()` 的 Future 完成，**或**播放态翻回 false。
///
/// [AudiobookPlayerController] 的激活串行尾只该串行化**激活**，不能押在 `play()` 的
/// Future 上——那个 Future 在 just_audio 里有一条永不完成的路径：音频会话激活被拒
/// （来电 / 音频焦点被别的 App 占着）时 `play()` 只把 playing 回滚成 false，
/// `playCompleter` 从未交给平台层，`pause()` / `stop()` 都解不开它。旧写法于是把
/// 串行尾永久卡住，此后每一次播放请求（播放键 / 通知栏 / 耳机）都排在它后面永不执行
/// ——「后台挂久了音频断了，且再也点不起来」（BUG-2961）。播放态翻回 false（被拒、
/// 暂停、播完、停止）正是这次激活的真实终点；Android / Darwin 后端「play 回调挂到
/// pause 才回」的语义也由它覆盖。[playingStream] 关闭（播放器已释放）同样算结束，
/// 不向等待 `play()` 的调用方抛 `StateError`。
///
/// 调用约定：[played] 必须是**刚刚**调用 `play()` 返回的 Future——just_audio 在
/// `play()` 的第一个 await 之前就同步把 playing 置 true，[playingStream] 的当前值
/// 因此已是这次激活的 true，不会被调用前残留的 false 立即放行。
///
/// 代价：「防交错」比押 play Future 弱一档——暂停落在上一次 `play()` 的
/// `setActive` await 窗口内时，下一次 play 可能与它各发一次平台 play 请求。原生后端
/// 忽略重复 play（just_audio 自己的注释也这么约定），多出的那个 completer 由本函数的
/// 播放态分支兜住，不会再卡死串行尾。
Future<void> playActivationSettled(
  Future<void> played,
  Stream<bool> playingStream,
) {
  return Future.any<void>(<Future<void>>[
    played,
    playingStream
        .firstWhere((bool playing) => !playing, orElse: () => false)
        .then((_) {}),
  ]);
}

/// BUG-3777 D：App 生命周期下阅读器是否对用户可见（喂给
/// [AudiobookPlayerController.setReaderVisible]）。`inactive` 仍算可见：桌面失焦、
/// iOS 下拉控制中心时画面还在；`hidden` / `paused` / `detached` 才是看不见、且即将
/// 或已经被系统挂起的状态。
bool readerVisibleForLifecycleState(AppLifecycleState state) =>
    state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;

class AudiobookPlayerController extends ChangeNotifier {
  /// [positionPollPeriod]：位置轮询周期，生产恒为默认 125 ms。只给测试换成远大于
  /// 用例耗时的值：真时间下这只墙钟计时器会在 seek 返回后的任意时刻插进一次
  /// 「seek 之后的真位置」，断言「尚未到位」的用例就与机器快慢赛跑。
  AudiobookPlayerController({
    @visibleForTesting
    Duration positionPollPeriod = const Duration(milliseconds: 125),
  }) : _positionPollPeriod = positionPollPeriod;

  final Duration _positionPollPeriod;

  // ── 内部状态 ──────────────────────────────────────────────────────────────

  final AudioPlayer _player = AudioPlayer();
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<bool>? _playingSub;

  /// BUG-3777 F：只为观测播放器平台错误（解码失败 / 输出设备丢失 / 后台被系统掐断）。
  /// 只记日志，不自动重试——重试会掩盖根因。
  StreamSubscription<PlaybackEvent>? _playbackErrorSub;
  StreamSubscription<void>? _noisySub;

  /// 主播放器的 play 激活串行尾：只负责**串行化并发 `play()`**，让两次激活不交错。
  ///
  /// **停止路径绝不允许 `await` 本字段**（守卫测试
  /// `audiobook_stop_darwin_play_semantics_test.dart`）。它挂的是
  /// `AudioPlayer.play()` 返回的 Future，而该 Future 的完成时机**因后端而异**：
  ///
  /// * media_kit（Windows / Linux）：平台接受 play 请求即完成。
  /// * just_audio 原生 Darwin（macOS / iOS 的 AVQueuePlayer）与 Android
  ///   （ExoPlayer）：把 play 的平台回调**挂起到 pause / complete / stop 才触发**
  ///   （见 `just_audio/darwin/Classes/AudioPlayer.m` 的 `_playResult`：`play:`
  ///   只把 `FlutterResult` 存起来，由 `pause` / `complete` / `stop` 释放）。
  ///
  /// 于是「播放中退出」时，若 [_stopPlaybackOnce] 先 `await` 本字段，就与**唯一能
  /// 解开它的** `_player.stop()` 形成循环等待：stop 永不返回、音频一路播到整本
  /// 结束；而 `AudiobookSession._stopInternal` 早已同步清空 `_book` / `_controller`
  /// 并 notify，播放条随之消失、controller 沦为孤儿——用户除杀进程外没有任何停止
  /// 入口。[_stopPlaybackOnce] 因此改为「先止声、后落库」，让 stop 成为解锁者。
  Future<void> _playActivationTail = Future<void>.value();

  /// 还没收尾的那一次激活（[_activateMainPlayer] 的 operation）；收尾后置回 null。
  ///
  /// 「播放」是一个**状态请求**（要它在播），不是一条要逐个执行的命令。在 Android /
  /// Darwin 后端上一次激活要挂到**下一次暂停**才收尾（见 [_playActivationTail]），所以
  /// 在播期间再来的 play 请求若排到它后面，就会在下一次暂停（查词暂停、屏末停、单句
  /// 试听到点停……）**之后**才执行，把刚停下的播放立刻顶回去（BUG-4349：查词弹窗顶栏
  /// 按过播放后，关弹窗的续播请求排在按钮那次激活后面，下一次查词暂停被它顶掉）。
  /// 因此在播 / 将要播期间的新请求一律并入这一次（见 [_activateMainPlayer]）。
  Future<void>? _outstandingActivation;

  /// [_outstandingActivation] 是否已经向播放器发出了 `play()`。发出之前它一定会起播，
  /// 新请求并入即可；发出之后只有播放器仍在播才算满足新请求——已经停了（收尾还在
  /// 途）的话新请求必须另起一次。
  bool _outstandingActivationIssued = false;

  /// 位置写入串行尾。周期写、后台 flush、最终 stop flush 共用一条队列，确保旧写入
  /// 不会在最终位置之后完成并反向覆盖数据库/缓存。
  Future<void> _positionWriteTail = Future<void>.value();

  bool _stopRequested = false;
  Future<void>? _stopPlaybackFuture;
  bool _teardownDone = false;

  /// 测试注入：模拟 stop 平台层抛错，验证 disposeAndRelease 仍完成资源收束。
  @visibleForTesting
  Future<void> Function()? debugStopMainPlayerForTesting;

  List<File> _audioFiles = [];

  List<File> get audioFiles => _audioFiles;

  /// 远端（流式）音频接缝；本机书为 null。非空时 [audioFiles] 只是撑下标的占位文件，
  /// **读音频内容一律走 [trackInputFor]**，不要碰 `audioFiles[i].path`。
  AudiobookRemotePlayback? _remotePlayback;
  AudiobookRemotePlayback? get remotePlayback => _remotePlayback;
  bool get isRemoteAudio => _remotePlayback != null;

  /// 第 [fileIndex] 个音频文件交给 ffmpeg 等外部进程读取时的输入：本机书是文件路径，
  /// 远端书是地址 + 现取的鉴权头（令牌临近过期会先刷新）。
  Future<AudiobookTrackInput> trackInputFor(int fileIndex) async {
    final AudiobookRemotePlayback? remote = _remotePlayback;
    if (remote != null) return remote.trackInput(fileIndex);
    return AudiobookTrackInput(input: _audioFiles[fileIndex].path);
  }

  AudioPlayer? _clipPlayer;

  /// 与 [_clipPlayer] 同生同灭的结果句柄（[playRange] 交给调用方）：片段播完 / 被停 /
  /// 被下一段顶掉 / 播放器停止或销毁时由 [_finishClipPlayback] 完成（FDN66-xurt）。
  RangePlayback? _clipPlayback;
  StreamSubscription<PlayerState>? _clipStateSub;
  StreamSubscription<Duration>? _clipPositionSub;

  /// 播放协调状态机：位置 tick 可信度、正文跨章、正文归属、单句试听、文字领读与一次性
  /// reveal 全在它里面（packages/fushi_audio `playback_coordinator.dart`）。本控制器只把
  /// just_audio 的事实与用户 / reader 的意图喂进去，执行它发出的 [PlaybackCommand]。
  late final AudiobookPlaybackCoordinator _coord = AudiobookPlaybackCoordinator(
    facts: _ControllerPlayerFacts(this),
    execute: _execute,
    positionPollPeriod: _positionPollPeriod,
  );

  /// 协调状态机的只读窥视口（测试断言阶段用）。
  @visibleForTesting
  AudiobookPlaybackCoordinator get coordinator => _coord;

  /// 文字领读临近屏末的精确停播计时器（[ArmPageStopTimer] 排、[CancelPageStopTimer]
  /// 撤）：位置轮询每 125 ms 一次，单靠轮询会漏出最多一个周期的下一句开头。
  Timer? _pageStopTimer;

  /// 文字领读刚变成生效：reader 据此让 VN 引擎补报一次当前屏范围。这次补报只
  /// **登记**屏范围（[onReaderPageBounds] 的 `adoptOnly`），不当成「用户翻屏」去挪
  /// 音频。
  VoidCallback? onTextLeadsActivated;

  void _execute(PlaybackCommand command) {
    switch (command) {
      case PauseMainPlayer():
        unawaited(_player.pause());
      case SeekMainPlayer(:final int fileIndex, :final int positionMs):
        unawaited(
          _player.seek(Duration(milliseconds: positionMs), index: fileIndex),
        );
      case RequestCrossChapter(:final int sectionIndex):
        onCrossChapter?.call(sectionIndex);
      case NotifyCueListeners():
        notifyListeners();
      case FireDisplayCueChanged():
        _displayCueSignal.fire();
      case SavePlaybackPosition(:final bool force):
        _maybeSavePosition(force: force);
      case FireCueEdgeWatch(
        :final CueEdgeWatch watch,
        :final CueEdgeWatchEvent event,
      ):
        switch (event) {
          case CueEdgeWatchEvent.none:
            break;
          case CueEdgeWatchEvent.reached:
            watch.onReached();
          case CueEdgeWatchEvent.rewound:
            watch.onRewound?.call();
        }
      case ArmPageStopTimer(
        :final Duration delay,
        :final TextLeadsPageBounds bounds,
      ):
        _pageStopTimer?.cancel();
        _pageStopTimer = Timer(delay, () {
          _pageStopTimer = null;
          _coord.onPageStopTimerFired(bounds);
        });
      case CancelPageStopTimer():
        _pageStopTimer?.cancel();
        _pageStopTimer = null;
      case AnnounceTextLeadsActivated():
        onTextLeadsActivated?.call();
    }
  }

  /// load() 完成前为未完成状态；seek 方法先 await 此 Completer 以避免
  /// 在音频源尚未就绪时 seek 导致位置归零。
  Completer<void> _loadReady = Completer<void>()..complete();

  /// 当前书的元数据（null = 未加载）。PR4 中用于更新锁屏媒体卡片。
  Audiobook? _audiobook;

  /// 当前书的元数据（PR4 集成时供外部读取）。
  Audiobook? get audiobook => _audiobook;

  /// 当前章 cue 的只读快照（按播放顺序），供按 textFragmentId 查找 cue。
  List<AudioCue> get chapterCuesSnapshot => _coord.chapterCues;

  /// 全书 cue（供收藏句子跨章匹配），[setAllBookCues] 设定。
  List<AudioCue> get allBookCuesSnapshot => _coord.allBookCues;

  /// 每个音频文件的时长（毫秒），下标 = audioFileIndex。由对齐 cue 的
  /// per-file 最大 endMs 推算（load-free，播放前即可用），供 [totalDuration]
  /// / [globalPosition] 显示用。空 = 无对齐数据，回退到 just_audio。
  List<int> _fileDurationsMs = const <int>[];

  /// clip 播放前主播放器是否正在播放，clip 结束后恢复。
  bool _resumeMainAfterClip = false;

  // ── 对外暴露的状态 ─────────────────────────────────────────────────────────

  /// 当前正在朗读的 cue（正文跟随句），null = 未定位到句子。句间静音里保持上一句。
  AudioCue? get currentCue => _coord.currentCue;

  /// 「显示句」（[displayCueForFloatingLyric]）换了的信号，只给显示面（悬浮字幕、
  /// 媒体通知副标题、书架迷你条）用；不走 [notifyListeners]，正文高亮 / 歌词跟随这些
  /// 按 [currentCue] 工作的监听者不被打扰（novel-15）。
  Listenable get displayCueChanged => _displayCueSignal;
  final _DisplayCueSignal _displayCueSignal = _DisplayCueSignal();

  /// 按播放器位置实时重算的整书句（不依赖 tick 填的 [currentCue]）。
  AudioCue? cueAtCurrentPositionInBook() => _coord.cueAtCurrentPositionInBook();

  /// 歌词层当前行（整书下标，-1 = 不可解析）；跨章过渡期间用按 tick 推进的播放所在句
  /// （BUG-3777 R1）。
  int get lyricsCueAllBookIdx => _coord.lyricsCueAllBookIdx;

  /// 悬浮字幕 / 媒体通知副标题 / 书架迷你条的「显示句」（TODO-1065, BUG-509）：首句
  /// 前显示首句、句间 gap 提前显示下一句；正文高亮的 hold 契约不改（见
  /// [AudiobookCueIndex.displayCueFor]）。
  AudioCue? get displayCueForFloatingLyric => _coord.displayCue;

  /// [displayCueForFloatingLyric] 在给定 cue 列表中的 0-based 索引（-1 = 未命中）。
  int displayCueIndexIn(List<AudioCue> cues) {
    final AudioCue? cue = displayCueForFloatingLyric;
    if (cue == null || cues.isEmpty) return -1;
    for (int i = 0; i < cues.length; i++) {
      if (AudiobookCueIndex.isSameCue(cues[i], cue)) return i;
    }
    return -1;
  }

  /// 当前章节 cue 列表长度（UI 用于 "第 x / n 句" 进度显示）。
  int get chapterCueCount => _coord.chapterCues.length;

  /// 当前 cue 在章节 cue 列表中的 0-based 索引（-1 = 未定位）。
  int get currentCueIdx => _coord.currentCueIndex;

  /// 当前 cue 在 [allBookCuesSnapshot] 中的索引（-1 = 未匹配），歌词模式用。
  int get allBookCueIdx => _coord.allBookCueIdx;

  /// [allBookCueIdx] 的位置驱动变体（BUG-872：歌词入场 / 恢复一次性锚定）。
  int get allBookCueIdxAtPosition => _coord.allBookCueIdxAtPosition;

  // ── PR8b: Follow audio ────────────────────────────────────────────────────

  /// 持久化后的 Follow audio 开关。UI 监听这个 ValueNotifier 切换磁铁图标。
  /// 值由 [load] 的 `initialFollowAudio` 初始化（调用方从 Hive 读），写入
  /// 靠 [setFollowAudio] 经 [onFollowAudioPersist] 落 Hive。
  final ValueNotifier<bool> followAudio = ValueNotifier<bool>(true);

  /// cue 跨章回调。当 cue 的 textFragmentId 解码出的 sectionIndex 与
  /// reader 当前挂载章节（[getCurrentReaderSection]）不一致、且 [followAudio]
  /// 与「按过播放」都已就绪时触发；只报新章的 index。
  ///
  /// 对齐 Sasayaki 原版 SasayakiPlayer.updateCue 行为：cue 与当前 reader 章
  /// 不同 → loadChapter(cue.chapterIndex, 0)。reader 页面接这个回调调
  /// `AudiobookBridge.requestSectionNav`，跳完务必回调
  /// [notifySectionRestoreCompleted] 把 chapterTransition 守卫清掉。
  ///
  /// 控制器不直接调桥，避免和 WebView 耦合；reader 页面是唯一持有
  /// InAppWebViewController 的地方。
  void Function(int sectionIndex)? onCrossChapter;

  /// 由 reader 页面提供：返回当前挂载的 chapter index（开书前 -1）。
  int Function()? getCurrentReaderSection;

  /// 边界跳句回调：skipToPrevCue 到章首 / skipToNextCue 到章尾时触发。
  /// delta = -1 (上一章末尾) 或 +1 (下一章开头)。
  /// reader 负责加载目标章 cues 并 seek。
  Future<void> Function(int delta)? onBoundarySkip;

  /// 显式跳句回调（BUG-1080）：[skipToCue] 漏斗成功定位目标后触发，带目标 cue。
  ///
  /// [skipToCue] 是**所有**显式句子跳转的唯一漏斗（skipToPrevCue / skipToNextCue /
  /// skipByCues / skipToCueIndex / playCueAndContinue，以及底栏按钮、媒体通知、
  /// 音量键、快捷键最终都汇聚到这里）。reader 借此把阅读统计的字数水位抬到目标
  /// cue 位置——「音频跳过的段落不算已读」，否则跳句后的 WebView 跟随滚动会被
  /// 进度回调误计成本次读到的新字数（幻象字数）。
  /// 控制器只报事件不做统计判断，与 [onBoundarySkip] 同样保持与 reader 解耦。
  void Function(AudioCue cue)? onExplicitCueJump;

  /// 大跨度音频跳转回调：一次显式 seek（拖进度 / 系统媒体控件拖动 / 点句播放 /
  /// 章节定位，即 [seekGlobalMs] / [seekMs] / [skipToCue] 三个漏斗）要把全书位置
  /// 挪动至少 [audioJumpThresholdSec] 时，在物理 seek **之前**带上出发点的全书
  /// 毫秒与这次跳转的来源动作（各漏斗的 `jumpSource` 参数，「跳转记录」面板的
  /// 副标题）触发。reader 借此把出发点压进「跳转回退」历史。快进快退
  /// （[seekRelative]）是步进不是跳转，不报；逐句切换跨度小于阈值，自然不报。
  void Function(int fromGlobalMs, JumpSource source)? onBeforeAudioJump;

  /// 音频移动多远才算「跳转」（秒）：逐句、几秒的修正、没听清往回拖一小段都不进回退
  /// 历史。读的是设置「阅读 › 有声书 › 返回原位置的跳转距离」的实时值（会话注入闭包，
  /// 见 AudiobookSession），未注入时取出厂默认 2 分钟（反馈 0AwuVqrNFn：旧值写死
  /// 15 秒，往回拖一分钟也弹返回胶囊）。
  int Function() audioJumpThresholdSec = _defaultAudioJumpThresholdSec;

  static int _defaultAudioJumpThresholdSec() =>
      kAudiobookJumpThresholdSecDefault;

  /// 从全书 [fromGlobalMs] 挪到 [targetGlobalMs] 是否构成一次进回退历史的「跳转」
  /// （阈值 [thresholdSec] 先夹进合理区间）。
  static bool isAudioJump({
    required int fromGlobalMs,
    required int targetGlobalMs,
    required int thresholdSec,
  }) =>
      (targetGlobalMs - fromGlobalMs).abs() >=
      normalizeAudiobookJumpThresholdSec(thresholdSec) * 1000;

  void _reportAudioJump(int targetGlobalMs, JumpSource source) {
    final void Function(int, JumpSource)? listener = onBeforeAudioJump;
    if (listener == null) return;
    final int fromMs = globalPosition.inMilliseconds;
    if (!isAudioJump(
      fromGlobalMs: fromMs,
      targetGlobalMs: targetGlobalMs,
      thresholdSec: audioJumpThresholdSec(),
    )) {
      return;
    }
    listener(fromMs, source);
  }

  /// 当前文件之前所有文件的累计时长：文件内偏移 → 全书毫秒。
  int _globalBaseOfFile(int fileIndex) {
    int base = 0;
    for (int i = 0; i < fileIndex && i < _fileDurationsMs.length; i++) {
      base += _fileDurationsMs[i];
    }
    return base;
  }

  /// [snapReaderToAudio] 的一次性强制 reveal：reader 的 `_onCueChanged` 读一次。
  bool consumeForceReveal() => _coord.consumeForceReveal();

  /// 播放位置被非连续移动的次数（只增不减），歌词「弹出停留」的连续播放判据。
  int get playbackJumpSerial => _coord.playbackJumpSerial;

  /// 显式跳句的一次性 reveal：当前句就是刚显式跳到的那句、且正文跟随开着时为真。
  bool consumeExplicitNavigationReveal() =>
      _coord.consumeExplicitNavigationReveal();

  /// Follow audio 开关变化时的持久化回调。Reader 页面 attach audiobook 时
  /// 装入这个字段（一般是 `(v) => repo.updateFollowAudio(bookKey, v)`），
  /// [setFollowAudio] 内部调用。独立于按钮 UI 让 play bar 只翻内存状态
  /// 不用知道 Hive。
  Future<void> Function(bool value)? onFollowAudioPersist;

  // ── 每本书独立的音画同步延迟 + 播放速度 ─────────────────────────────────
  // 对齐 upstream Sasayaki 的 "per-book delay and speed, both saved"。
  // 延迟为正时音频领先文字（cue 查询位置要向前扣），为负时滞后。
  // Reader 页面在 load 后经下面两个 persist 回调把新值落 Hive。

  /// 音画同步延迟（毫秒）。UI 订阅这个 ValueNotifier 展示当前偏移。
  final ValueNotifier<int> delayMs = ValueNotifier<int>(0);

  /// 延迟变化时的持久化回调。
  Future<void> Function(int ms)? onDelayPersist;

  /// 播放速度变化时的持久化回调。内部在 [setSpeed] 调用。
  Future<void> Function(double speed)? onSpeedPersist;

  /// 音量变化时的持久化回调。内部在 [setVolume] 调用（与 [onSpeedPersist] 同型）。
  Future<void> Function(double volume)? onVolumePersist;

  // ── 音量 ─────────────────────────────────────────────────────────────────
  double get volume => _player.volume;

  Future<void> setVolume(double v) async {
    final double clamped = v.clamp(0.0, 2.0);
    final double prev = _player.volume;
    await _player.setVolume(clamped);
    notifyListeners();
    if ((clamped - prev).abs() < 0.001) return;
    final Future<void> Function(double)? persist = onVolumePersist;
    if (persist != null) {
      unawaited(persist(clamped));
    }
  }

  // ── 图片暂停 ───────────────────────────────────────────────────────────────
  // 遇到图片时自动暂停播放，停留指定秒数后恢复。0 = 不暂停。默认值与持久层同源
  // （[AudiobookRepository.defaultImagePauseSec]，没存过值的书吃它）。

  final ValueNotifier<int> imagePauseSec = ValueNotifier<int>(
    AudiobookRepository.defaultImagePauseSec,
  );

  Future<void> Function(int sec)? onImagePausePersist;

  Timer? _imagePauseTimer;

  /// TODO-2389：[awaitImageChapterPause] 的在途 Completer。它必须是控制器字段而
  /// 不是局部变量——否则唯一能完成它的只有 [_imagePauseTimer] 回调，而该定时器在
  /// 全文 7 处被 cancel（[triggerImagePause] / [awaitImageChapterPause] 自身重入 /
  /// [load] / [play] / [pause] / [stopPlayback] / [_teardownForDispose]），每一处
  /// 都会让 `await done.future` 永久挂起 → reader 的
  /// `_pauseThroughImageOnlyChapters` 的 finally 永不执行 →
  /// `setImageChapterPauseActive(false)` 不执行 → 进程级 `_imageChapterPauseActive`
  /// 卡 true → [notifySectionRestoreCompleted] 永久早退 → cue 驱动的跨章推进直到
  /// 下次 [load] 新有声书前彻底失效。
  Completer<void>? _imageChapterPauseCompleter;

  /// TODO-2389：双 epoch。reader 级（换书/停止/销毁）与单次图片章停留级各一个。
  /// 作废一轮停留时**先递增 epoch 再 complete**，被唤醒的旧续体只能收尾返回，
  /// 不得恢复播放或改状态（否则「取消」变成「立刻恢复播放」）。
  int _readerTransitionEpoch = 0;
  int _imageChapterPauseEpoch = 0;

  /// 当前是否处于图片暂停等待中。
  ///
  /// 跨章停留（[awaitImageChapterPause]）在「已 pause、定时器尚未武装」的窗口里
  /// 没有 Timer，只有 Completer，也必须算作等待中。
  bool get isImagePaused =>
      (_imagePauseTimer?.isActive ?? false) ||
      _imageChapterPauseCompleter != null;

  bool _ownsImageChapterPause({
    required int readerTransitionEpoch,
    required int imageChapterPauseEpoch,
  }) {
    return readerTransitionEpoch == _readerTransitionEpoch &&
        imageChapterPauseEpoch == _imageChapterPauseEpoch;
  }

  /// 结束当前 await-based 图片章停留，但绝不由失效 continuation 恢复播放。
  ///
  /// Timer 与 Completer 必须成对处理：只 cancel Timer 会让
  /// [awaitImageChapterPause] 永久挂起；只 complete Completer 又会让旧 await 续体
  /// 继续跑到恢复播放。先递增 epoch，再 complete，使续体只能收尾返回。
  ///
  /// **所有** cancel [_imagePauseTimer] 的位置都必须走本方法（或
  /// [_invalidateReaderTransition]），不得再出现裸 `_imagePauseTimer?.cancel()`；
  /// 守卫见 `test/media/audiobook/image_chapter_pause_cancel_test.dart`。
  void _invalidateImageChapterPause() {
    _imageChapterPauseEpoch++;
    _imagePauseTimer?.cancel();
    _imagePauseTimer = null;
    final Completer<void>? pending = _imageChapterPauseCompleter;
    _imageChapterPauseCompleter = null;
    if (pending != null && !pending.isCompleted) {
      pending.complete();
    }
  }

  /// reader 级作废：换书 / 停止播放 / 销毁控制器。控制器是进程级会话对象，
  /// 可被相邻两个 reader State 复用，此处递增 reader epoch 让上一个 owner 的
  /// 在途停留续体彻底失效。
  void _invalidateReaderTransition() {
    _readerTransitionEpoch++;
    _invalidateImageChapterPause();
    _readerMovedDuringImagePause = false;
  }

  /// BUG-890：图片等待（自动暂停）窗口内用户是否手动翻页离开了插图那句。
  /// 图片等待到点自动恢复播放时，若为真则**不**强制把 reader 拽回音频位
  /// （否则把用户手动翻到的位置吃掉）——让跟随只在播放推进到下一句时经
  /// 手动导航护栏（[UserHoldsReaderOnCue]）自然接管。由 [noteManualReaderNavigation]
  /// 在 [isImagePaused] 期间置真，定时器回调消费后复位，生命周期各点复位防泄漏。
  bool _readerMovedDuringImagePause = false;

  /// 纯决策：图片等待自动恢复播放时是否应把 reader 强制 snap 回音频位。
  /// 用户在暂停窗口内手动翻页离开（[readerMovedDuringPause] 为真）→ 不 snap。
  @visibleForTesting
  static bool shouldSnapAfterImagePauseResume({
    required bool readerMovedDuringPause,
  }) => !readerMovedDuringPause;

  /// 插图停留秒数上限（BUG-3891：设置项改成可自定义秒数的步进器，原先只有
  /// 0/5/10/15 四档）。
  static const int maxImagePauseSec = 60;

  /// 从「关」打开插图停留时的初始秒数（所有者 2026-10-31：默认关，打开默认 5 秒）。
  static const int imagePauseOnSec = 5;

  /// 停留步进器往上调一档：关着时直接到 [imagePauseOnSec]，开着时 +1 秒。
  /// 往下照常 -1 秒，减到 0 即关。
  static int imagePauseStepped(int current, int next) =>
      current == 0 && next > 0 ? imagePauseOnSec : next;

  void setImagePauseSec(int sec) {
    final int clamped = sec.clamp(0, maxImagePauseSec);
    if (imagePauseSec.value == clamped) return;
    imagePauseSec.value = clamped;
    final Future<void> Function(int)? persist = onImagePausePersist;
    if (persist != null) {
      unawaited(persist(clamped));
    }
  }

  /// BUG-3777 D：阅读器此刻是否对用户可见（reader 按 App 生命周期喂进来）。
  ///
  /// 图片停留的语义是「暂停几秒让用户看插图」——看不见时没有插图可看，停留只剩副
  /// 作用：iOS 后台暂停后 App 立刻被挂起，负责恢复播放的 Dart [Timer] 永不触发；
  /// Android 暂停让媒体会话离开 playing、前台服务降级，进程同样会被冻结。两平台都
  /// 表现为「后台听着听着就停了、再也不自己接上」。所以不可见时不发起停留，变不可见
  /// 那一刻在途的停留立即结束并恢复播放。
  bool _readerVisible = true;

  /// 测试 / 诊断用。
  bool get readerVisible => _readerVisible;

  void setReaderVisible(bool visible) {
    if (_readerVisible == visible) return;
    _readerVisible = visible;
    if (visible || !isImagePaused) return;
    // 在途停留（同 DOM 插图 / 整章插图两种）成对作废：整章停留的 await 续体只收尾
    // 返回（reader 的跨章序列照常走完 finally），恢复播放由这里统一发起。
    _invalidateImageChapterPause();
    _readerMovedDuringImagePause = false;
    if (!_player.playing) unawaited(_activateMainPlayer());
    notifyListeners();
  }

  /// 由 reader 页面在检测到图片后调用。暂停播放并在 [imagePauseSec] 秒后恢复。
  void triggerImagePause() {
    final int sec = imagePauseSec.value;
    if (sec <= 0 || !_player.playing) return;
    if (!_readerVisible) return;
    // TODO-2389：成对作废（cancel Timer + complete 在途 Completer）。
    _invalidateImageChapterPause();
    // BUG-890：新一轮图片等待开始，复位“窗口内是否手动翻页”标志。
    _readerMovedDuringImagePause = false;
    unawaited(_player.pause());
    _imagePauseTimer = Timer(Duration(seconds: sec), () {
      _imagePauseTimer = null;
      // BUG-890：消费并复位标志（无论下面是否恢复都清，防泄漏到下一轮）。
      final bool readerMoved = _readerMovedDuringImagePause;
      _readerMovedDuringImagePause = false;
      if (!_player.playing) {
        unawaited(_activateMainPlayer());
        // 暂停时视口停在插图上；恢复后把视口拉回当前 cue（插图后那句），
        // 让 reader 的 _onCueChanged 以 forceReveal 续上 audio-follow（snapReaderToAudio
        // 内部会 notifyListeners）。
        // BUG-890：但若用户在这几秒暂停窗口内已手动翻页离开插图那句，则不强制
        // snap——否则把用户手动翻到的位置吃掉。既有 _manualReaderOverrideCue 护栏
        // 会让恢复后“同一句”期间保位不跳，跟随只在播放推进到下一句时自然接管。
        if (shouldSnapAfterImagePauseResume(
          readerMovedDuringPause: readerMoved,
        )) {
          snapReaderToAudio();
        }
      }
    });
    notifyListeners();
  }

  /// TODO-1037：跨章推进经过「独立成章的纯图片页」时的停留。
  ///
  /// 与 [triggerImagePause] 的区别：后者是 reader 在**已渲染章同一 DOM 内**两条
  /// 相邻 cue 锚点间跨过 `<img>` 时调用（`window.__fushiImageBetween`），用一次性
  /// Timer 暂停 + 到点自恢复，调用方不等待。但纯图片章没有 cue → cue 驱动的跨章会
  /// 一步从文本章 N 跳到下一个有文本的章 N+k，中间整章是图片的章从不挂载、从不被
  /// 那条 DOM 内判定看见（两锚点在不同章 DOM，`document.contains(prev)` 直接返回
  /// null），所以图片等待对独立成章的图片页彻底失效（BUG）。
  ///
  /// 修复方向 A：reader 在跨章落定前枚举中间纯图片章，对每一章导航过去并调用本
  /// 方法停留 [imagePauseSec] 秒。本方法是 **await-based**（reader 要顺序停留多张图
  /// 再继续到目标章），复用 [triggerImagePause] 同一套「暂停播放→等 imagePauseSec
  /// 秒→恢复播放」原语，不新造定时器语义；用同一 [_imagePauseTimer] 字段记录在途
  /// 停留，让 [isImagePaused] 在跨章停留期间也为真。
  ///
  /// 坑1（[triggerImagePause] 的 `!_player.playing` 早返回）规避：跨章停留是「正
  /// 在跟随播放时跨过整章图片」，进来时 player 必为 playing（cue 推进才驱动跨章），
  /// 本方法主动 `pause()`→等待→`play()`，不照搬那条「非播放即早退」守卫（它防的是
  /// 用户已手动暂停时不该再被图片暂停二次接管，与本路径语义不同）。仍受
  /// `imagePauseSec > 0` 门控：等于 0（图片等待关）时直接返回，调用方按原跨章直跳。
  ///
  /// TODO-2389（挂起根因）：本方法必须在**任何**取消点都能返回，否则 reader 的
  /// `_pauseThroughImageOnlyChapters` 的 finally 永不执行，跨章推进永久失效。
  /// 在途状态记在 [_imageChapterPauseCompleter] + 双 epoch 上，取消点统一走
  /// [_invalidateImageChapterPause] / [_invalidateReaderTransition]。
  ///
  /// TODO-2369（不得阻塞到播放停止）：末尾恢复播放用 `unawaited`，见那里的注释。
  Future<void> awaitImageChapterPause() async {
    final int sec = imagePauseSec.value;
    if (sec <= 0) return;
    // BUG-3777 D：后台看不见插图，不停留（见 [setReaderVisible]）。
    if (!_readerVisible) return;
    // 自身重入：上一轮停留成对作废，本轮拿新 epoch。
    _invalidateImageChapterPause();
    final int readerTransitionEpoch = _readerTransitionEpoch;
    final int imageChapterPauseEpoch = _imageChapterPauseEpoch;
    final Completer<void> done = Completer<void>();
    _imageChapterPauseCompleter = done;

    if (_player.playing) {
      // `_player.pause()` 要等平台确认；本轮若在这段窗口里被作废（用户按暂停 /
      // 退出阅读器 / 换书），done 已被完成，这里不再干等平台。
      await Future.any<void>(<Future<void>>[_player.pause(), done.future]);
    }
    if (!_ownsImageChapterPause(
      readerTransitionEpoch: readerTransitionEpoch,
      imageChapterPauseEpoch: imageChapterPauseEpoch,
    )) {
      return;
    }
    notifyListeners();
    _imagePauseTimer = Timer(Duration(seconds: sec), () {
      if (!_ownsImageChapterPause(
        readerTransitionEpoch: readerTransitionEpoch,
        imageChapterPauseEpoch: imageChapterPauseEpoch,
      )) {
        return;
      }
      _imagePauseTimer = null;
      if (identical(_imageChapterPauseCompleter, done)) {
        _imageChapterPauseCompleter = null;
      }
      if (!done.isCompleted) done.complete();
    });
    await done.future;
    if (!_ownsImageChapterPause(
      readerTransitionEpoch: readerTransitionEpoch,
      imageChapterPauseEpoch: imageChapterPauseEpoch,
    )) {
      return;
    }
    // 停留结束恢复播放，让 cue 推进继续把文字带到下一章。reader 侧在跨章序列收尾
    // 时统一 notify / reanchor，这里只负责恢复播放时钟。
    if (!_player.playing) {
      // TODO-2369：不能 await。本方法的契约是「这一张整章插图停留结束」，不是
      // 「播放已重新建立」；把二者绑在一起就把 reader 的跨章 finally 押在了播放
      // 激活上。just_audio 的 `play()` Future 在若干寻常路径上**永远不会完成**：
      // 音频会话激活被拒（来电/音频焦点被抢）时走 else 分支，playCompleter 从不
      // complete 而末尾仍 `await playCompleter.future`；`_sendPlayRequest` 也会在
      // `playing` 已翻回 false 时 defensive-return 丢掉 completer。一旦挂住，
      // `setImageChapterPauseActive(false)` 永不执行，跨章推进永久失效。
      // 仍然走 [_activateMainPlayer]（不得退回裸 `_player.play()`），保留
      // `_stopRequested` 门与 `_playActivationTail` 串行化（BUG-1240）。
      unawaited(_activateMainPlayer());
    }
    notifyListeners();
  }

  /// TODO-1037：reader 在「跨章中间存在纯图片章」的多步停留序列期间持住跨章守卫，
  /// 序列结束由最终目标章的 [notifySectionRestoreCompleted] 放掉。
  void holdChapterTransition() => _coord.holdChapterTransition();

  /// TODO-1037（重入竞态根因）：reader 在整段图片章停留序列期间置真——中间章载入的
  /// 落地回执同步到达时，不放守卫、不重算（否则一步跳过剩余图片章）。
  void setImageChapterPauseActive(bool active) =>
      _coord.setImageChapterSequenceActive(active);

  /// 是否正在播放。
  bool get isPlaying => _player.playing;

  /// 当前位置：第几个音频文件、文件内毫秒（含激活落点的瞬态修正）。远端书的进度
  /// 同步用它换算全书真实秒数。
  ({int fileIndex, int positionMs}) get currentFilePosition =>
      _effectiveFilePosition;

  /// cue 时间域的此刻位置（音频文件下标 + 文件内毫秒，已扣音画延迟 [delayMs]），与
  /// [AudioCue.startMs] / [AudioCue.endMs] 同一量纲——播放 tick 查当前句用的就是它。
  ({int fileIndex, int cueMs}) get cueClock {
    final ({int fileIndex, int positionMs}) at = _effectiveFilePosition;
    return (
      fileIndex: at.fileIndex,
      cueMs: (at.positionMs - delayMs.value).clamp(0, 1 << 30),
    );
  }

  /// 句内时刻观察（分页「读到页边就翻」，反馈 tUJsiLpL9d）：[cue] 正在播、cue 时钟
  /// 走到 [atMs] 时在播放 tick 里调一次 [onReached]；退回 [rewindBelowMs] 之前时调一次
  /// [onRewound]。触发任一路后自动撤掉。同时只挂一枚，新设覆盖旧的；换句后旧观察不再
  /// 触发（判据见 [cueEdgeWatchEvent]）。
  void setCueEdgeWatch({
    required AudioCue cue,
    int? atMs,
    int? rewindBelowMs,
    required void Function() onReached,
    void Function()? onRewound,
  }) {
    _coord.setCueEdgeWatch(
      CueEdgeWatch(
        cue: cue,
        atMs: atMs,
        rewindBelowMs: rewindBelowMs,
        onReached: onReached,
        onRewound: onRewound,
      ),
    );
  }

  void clearCueEdgeWatch() => _coord.clearCueEdgeWatch();

  /// 当前全局播放位置。
  Duration get position =>
      Duration(milliseconds: _effectiveFilePosition.positionMs);

  /// 当前文件时长（per-file，供 [seekRelative] / [seekMs] 钳制用）。
  Duration get duration => _player.duration ?? Duration.zero;

  /// 全书总时长（所有音频文件时长之和）。优先用对齐 cue 推算（播放前即可用，
  /// 无需解码音频）；无 cue 数据时回退到 just_audio 当前文件时长。
  ///
  /// 与 [duration]（per-file，供 seek 钳制）不同，这是显示用的「总长度」。
  Duration get totalDuration {
    final Duration? playerDur = _player.duration;
    if (_fileDurationsMs.isNotEmpty) {
      int sum = 0;
      for (int i = 0; i < _fileDurationsMs.length - 1; i++) {
        sum += _fileDurationsMs[i];
      }
      sum += _lastFileSpanMs(_fileDurationsMs, _knownLastFileDurationMs);
      if (sum > 0) return Duration(milliseconds: sum);
    }
    return playerDur ?? Duration.zero;
  }

  /// 末文件的真实时长（毫秒）：只有当前正播末文件且 just_audio 已给出时长时才知道，
  /// 否则 null。cue 估算到「末句结束」会比真实文件短（片尾静音 / 音乐不在 cue 里），
  /// 全书时间轴的末端要按它延长——[totalDuration] 与 [seekGlobalMs] 共用这一个口径，
  /// 否则进度条显示得出片尾却拖不进去（sGoT-tNpkx）。前序文件仍用 cue 估算（与持久化
  /// 的全书毫秒编码一致，不能改）。
  ///
  /// 真实时长还没报出（冷启动恢复后、首次激活平台前，平台根本没载入该文件）时，
  /// 当前落在末文件里的位置本身就是它真实时长的下界：位置来自上次真实播放
  /// （HBK-AUDIT-036：load 不再按 cue 估算夹末文件）。取它，保证时间轴末端
  /// 永远盖住当前位置——否则进度条显示「1:10 / 0:18」，按 [totalDuration] 夹目标的
  /// 跳转会把片尾位置拽回末句结束。真实时长到达后 just_audio 的位置被夹在时长内，
  /// 两者取大即真实时长。
  int? get _knownLastFileDurationMs {
    if (_fileDurationsMs.isEmpty) return null;
    final int lastIndex = _fileDurationsMs.length - 1;
    int? known;
    if ((_player.currentIndex ?? 0) == lastIndex) {
      final int? ms = _player.duration?.inMilliseconds;
      if (ms != null && ms > 0) known = ms;
    }
    final ({int fileIndex, int positionMs}) at = _effectiveFilePosition;
    if (at.fileIndex == lastIndex &&
        at.positionMs > 0 &&
        (known == null || at.positionMs > known)) {
      known = at.positionMs;
    }
    return known;
  }

  /// 末文件在全书时间轴上的跨度：cue 估算与已知真实时长取较大者。
  static int _lastFileSpanMs(
    List<int> fileDurationsMs,
    int? lastFileDurationMs,
  ) {
    final int estimate = fileDurationsMs.isEmpty ? 0 : fileDurationsMs.last;
    if (lastFileDurationMs == null || lastFileDurationMs <= estimate) {
      return estimate;
    }
    return lastFileDurationMs;
  }

  /// 全书累计播放位置 = 当前文件之前所有文件时长之和 + 当前文件内位置。
  /// 与 [totalDuration] 配对供进度条显示；无 cue 数据时退化为当前文件位置。
  ///
  /// 前序文件用 cue 估算时长累加，当前文件内用真实 `_player.position`——
  /// 二者精度不同，跨文件瞬间可能轻微抖动（真实文件长常 > 末句 endMs），
  /// 仅结尾几百毫秒的视觉抖动，不影响只读进度条的正确性。
  Duration get globalPosition {
    final ({int fileIndex, int positionMs}) at = _effectiveFilePosition;
    int base = 0;
    for (int i = 0; i < at.fileIndex && i < _fileDurationsMs.length; i++) {
      base += _fileDurationsMs[i];
    }
    return Duration(milliseconds: base + at.positionMs);
  }

  /// 当前速度。
  double get speed => _player.speed;

  /// 各音频文件时长（毫秒，按 [audioFiles] 顺序）；未就绪时为空。只读快照。
  List<int> get fileDurationsMs => List<int>.unmodifiable(_fileDurationsMs);

  /// 某句 cue 在全书时间轴上的起点（毫秒）：其所在文件之前所有文件时长之和 +
  /// 文件内 [AudioCue.startMs]。有声书面板的章节时间戳用它，与 [globalPosition]
  /// 同一套累加口径。
  int globalMsOfCue(AudioCue cue) {
    int base = 0;
    for (
      int i = 0;
      i < cue.audioFileIndex && i < _fileDurationsMs.length;
      i++
    ) {
      base += _fileDurationsMs[i];
    }
    return base + cue.startMs;
  }

  /// 全书时间轴上的 seek：把 [globalMs] 拆成（文件下标, 文件内偏移）。同文件走
  /// [seekMs]；跨文件走与 [skipToCue] 同一条显式 seek 路径（`_player.seek(index:)`
  /// + 抑制窗，位置落定后由 `_updateCurrentCue` 清旗）。文件时长未知（单文件 /
  /// 未就绪）时退回 [seekMs]。有声书面板的整书进度条用它。
  ///
  /// [jumpSource]：构成大跨度跳转时报给 [onBeforeAudioJump] 的来源（默认拖进度条）。
  Future<void> seekGlobalMs(
    int globalMs, {
    JumpSource jumpSource = JumpSource.progressBar,
  }) async {
    await _loadReady.future;
    _reportAudioJump(globalMs, jumpSource);
    if (_fileDurationsMs.isEmpty) {
      await _seekWithinFile(globalMs);
      return;
    }
    final ({int fileIndex, int offsetMs}) target = splitGlobalMs(
      globalMs,
      _fileDurationsMs,
      lastFileDurationMs: _knownLastFileDurationMs,
    );
    final int currentIndex = _player.currentIndex ?? 0;
    if (target.fileIndex == currentIndex) {
      await _seekWithinFile(target.offsetMs);
      return;
    }
    _coord.beginExplicitSeek(target.fileIndex, target.offsetMs);
    await _seekPlatformForExplicitSeek(target.fileIndex, target.offsetMs);
    notifyListeners();
  }

  /// 把全书毫秒拆成（文件下标, 文件内偏移）：越界夹到末文件末尾。纯函数，供
  /// [seekGlobalMs] 与测试共用。
  ///
  /// [lastFileDurationMs]：末文件的真实时长（已知时）。末文件的上界取它与 cue 估算的
  /// 较大者，与 [totalDuration] 同口径——否则拖到片尾会被夹回末句结束（sGoT-tNpkx）。
  ///
  /// [clampLastFile] 为假时末文件不设上界（落点在末文件内的偏移原样保留）：给末文件
  /// 真实时长尚不可知、上界要等平台报出时长后再施加的调用方（冷启动恢复存档）。
  static ({int fileIndex, int offsetMs}) splitGlobalMs(
    int globalMs,
    List<int> fileDurationsMs, {
    int? lastFileDurationMs,
    bool clampLastFile = true,
  }) {
    int remaining = globalMs < 0 ? 0 : globalMs;
    int fileIndex = 0;
    for (; fileIndex < fileDurationsMs.length - 1; fileIndex++) {
      final int d = fileDurationsMs[fileIndex];
      if (remaining < d) break;
      remaining -= d;
    }
    final bool isLast = fileIndex >= fileDurationsMs.length - 1;
    if (isLast && !clampLastFile) {
      return (fileIndex: fileIndex, offsetMs: remaining);
    }
    final int last = fileDurationsMs.isEmpty
        ? 0
        : isLast
        ? _lastFileSpanMs(fileDurationsMs, lastFileDurationMs)
        : fileDurationsMs[fileIndex];
    if (remaining > last) remaining = last;
    return (fileIndex: fileIndex, offsetMs: remaining);
  }

  // ── 章 → 首句 cue 缓存（面板章节时间戳 / 章节点击定位） ─────────────────
  final Map<int, AudioCue?> _sectionFirstCueCache = <int, AudioCue?>{};

  /// 某章（EPUB section 下标）在**全书** cue 里的首句；该章没有 cue → null。按章
  /// 缓存，[setAllBookCues] / [load] 时失效。与 [sentenceAudioCuesForSection]
  /// 不同——那个只看当前章 cue 列表。
  AudioCue? sectionFirstCue(int sectionIndex) {
    return _sectionFirstCueCache.putIfAbsent(sectionIndex, () {
      AudioCue? best;
      int bestMs = 0;
      for (final AudioCue cue in _coord.allBookCues) {
        final SubtitleRematchFragment? frag = SubtitleRematchCodec.tryDecode(
          cue.textFragmentId,
        );
        if (frag == null || frag.sectionIndex != sectionIndex) continue;
        final int ms = globalMsOfCue(cue);
        if (best == null || ms < bestMs) {
          best = cue;
          bestMs = ms;
        }
      }
      return best;
    });
  }

  /// 某章内、章内偏移 ≥ [fromOffset] 的第一句（按全书时间最早）。[fromOffset] ≤ 0
  /// 即 [sectionFirstCue]。偏移默认取 cue 自身的 normCharStart；阅读器给出
  /// [offsetOf]（音频坐标 → 学习单位，与目录锚点同尺）时以它为准，映射不出的 cue
  /// 退回 normCharStart。同一 spine 内按锚点分节的目录项靠它定位（HBK040）；不缓存，
  /// 调用方自己记忆。
  AudioCue? sectionCueFrom(
    int sectionIndex,
    int fromOffset, {
    int? Function(SubtitleRematchFragment fragment)? offsetOf,
  }) {
    if (fromOffset <= 0) return sectionFirstCue(sectionIndex);
    AudioCue? best;
    int bestMs = 0;
    for (final AudioCue cue in _coord.allBookCues) {
      final SubtitleRematchFragment? frag = SubtitleRematchCodec.tryDecode(
        cue.textFragmentId,
      );
      if (frag == null || frag.sectionIndex != sectionIndex) continue;
      final int offset = offsetOf?.call(frag) ?? frag.normCharStart;
      if (offset < fromOffset) continue;
      final int ms = globalMsOfCue(cue);
      if (best == null || ms < bestMs) {
        best = cue;
        bestMs = ms;
      }
    }
    return best;
  }

  /// 某章首句在全书时间轴上的起点（毫秒）；该章没有 cue → null。
  int? sectionStartGlobalMs(int sectionIndex) {
    final AudioCue? first = sectionFirstCue(sectionIndex);
    return first == null ? null : globalMsOfCue(first);
  }

  // ── 初始化 ─────────────────────────────────────────────────────────────────

  /// 加载有声书并配置音频会话。
  ///
  /// [audiobook]           有声书元数据（已存入 Isar）。
  /// [audioFiles]          按顺序排列的音频文件列表（与 AudioCue.audioFileIndex 对应）。
  /// [initialFollowAudio]  Follow audio 开关初值；调用方应从
  ///                       `AudiobookRepository.readFollowAudio` 取得。
  ///
  /// 加载完成后会从 Hive (`appModel` box) 读取上次保存的播放位置并
  /// `seek` 过去，避免页面重建（背景回前台 / 路由重建）时音频从头开始。
  ///
  /// [audioSources] 非空时用它代替按 [audioFiles] 建的文件源（TTS 朗读：每句一个
  /// 按需合成的流式源），两者必须一一对应——[audioFiles] 仍是制卡切句子音频时读的
  /// 本地路径。
  ///
  /// [remotePlayback] 非空 = 远端（流式）书：[audioFiles] 是占位文件，[audioSources]
  /// 由它提供，句子回放与制卡取音频走它（见 [trackInputFor]）。
  Future<void> load({
    required Audiobook audiobook,
    required List<File> audioFiles,
    List<AudioSource>? audioSources,
    AudiobookRemotePlayback? remotePlayback,
    bool initialFollowAudio = true,
    int initialDelayMs = 0,
    double initialSpeed = 1.0,
    int initialPositionMs = 0,
    int initialImagePauseSec = AudiobookRepository.defaultImagePauseSec,
    double initialVolume = 1.0,
  }) async {
    // 新一轮加载：旧 Completer 若未完成则补完（防上次 load 异常中断），
    // 再建新的未完成 Completer 阻塞后续 seek 直到本次 load 结束。
    if (!_loadReady.isCompleted) _loadReady.complete();
    // 本轮载入只认自己的 Completer：并发的下一轮 load 会换掉字段，旧轮的收尾不得
    // 提前放开新一轮的门（也不能对新 Completer 二次 complete 抛 StateError）。
    final Completer<void> ready = Completer<void>();
    _loadReady = ready;
    // 门必须在 load 的每条退出路径上打开：seek 与 play（BUG-3430 起 play 也等这道门，
    // 且串在 _playActivationTail 上）都在等它。载入中途抛错（stop / 音频会话配置 /
    // setAudioSource）若漏开门，此后每一次播放都永远挂起。
    try {
      _audiobook = audiobook;
      _audioFiles = audioFiles;
      _remotePlayback = remotePlayback;
      _rebuildFileDurations();
      // Follow audio / delay / speed 状态由调用方从持久层读出传入；不触发
      // persist 回调 —— 载入不是用户操作，又把同值写回 Hive 就是循环。
      followAudio.value = initialFollowAudio;
      delayMs.value = initialDelayMs;
      imagePauseSec.value = initialImagePauseSec;
      // TODO-2389：换书是 reader 级作废——成对处理 Timer/Completer 并让上一本书的
      // 在途停留续体彻底失效（顺带复位 _readerMovedDuringImagePause）。
      _invalidateReaderTransition();
      // 上一本书的协调状态（屏范围、跨章守卫、显式 seek / 激活落点、reveal）全部作废；
      // 跟随开关已换成新书的值，文字领读据此重算。
      _coord.resetForLoad();

      await _player.stop();
      _positionSub?.cancel();
      _playingSub?.cancel();
      _playbackErrorSub?.cancel();

      await _configureAudioSession();

      if (audioSources != null) {
        assert(audioSources.length == audioFiles.length);
        try {
          await _player
              .setAudioSource(
                concatenateAudiobookSources(audioSources),
                preload: false,
              )
              .timeout(const Duration(seconds: 60));
        } catch (e, stack) {
          debugPrint('AudiobookController.setSource(stream): $e\n$stack');
          rethrow;
        }
      } else if (audioFiles.length == 1) {
        try {
          await _player
              .setAudioSource(
                AudioSource.file(audioFiles.first.path),
                preload: false,
              )
              .timeout(const Duration(seconds: 60));
        } catch (e, stack) {
          debugPrint('AudiobookController.setSource: $e\n$stack');
          debugPrint('[fushi-audiobook] setAudioSource failed: $e');
          rethrow;
        }
      } else {
        final List<AudioSource> sources = [];
        for (final File f in audioFiles) {
          sources.add(AudioSource.file(f.path));
        }
        try {
          await _player
              .setAudioSource(
                concatenateAudiobookSources(sources),
                preload: false,
              )
              .timeout(const Duration(seconds: 60));
        } catch (e, stack) {
          debugPrint('AudiobookController.setSource: $e\n$stack');
          debugPrint('[fushi-audiobook] setAudioSource (multi) failed: $e');
          rethrow;
        }
      }

      // 恢复上次播放位置（页面重建场景下避免音频回到 0）。
      // BUG-2330：持久化的是**全书**毫秒（[globalPosition] 口径）。多文件有声书要按
      // 各文件时长拆成（文件下标, 文件内偏移）再 seek——调用方须在 load 前
      // [setAllBookCues] 灌好 cue 才有 [_fileDurationsMs]；没有（单文件 / 无对齐）时
      // 全书毫秒 = 文件内毫秒，退化为裸 seek。旧数据里多文件书存的是「不知哪个文件
      // 的文件内毫秒」，按全书毫秒解释落点 ≤ 旧行为（旧行为恒落文件 0），不会更糟。
      final int savedMs = initialPositionMs;
      if (savedMs > 0) {
        _coord.notePlaybackJump();
        try {
          if (_fileDurationsMs.isEmpty) {
            await _player.seek(Duration(milliseconds: savedMs));
          } else {
            // HBK-AUDIT-036：新源刚设好、平台还没载入，末文件真实时长此刻不可知
            // （[_knownLastFileDurationMs] 恒为 null）。按 cue 估算（末句结束）夹上界
            // 会把存在片尾静音 / 音乐里的存档拽回末句——只保留目标文件与文件内偏移，
            // 上界交给真正知道该文件时长的平台：越界落点在平台载入后落到文件末尾，
            // 激活落点判定（[classifyActivationTick] 的 unreachable）随即放行。
            final ({int fileIndex, int offsetMs}) target = splitGlobalMs(
              savedMs,
              _fileDurationsMs,
              clampLastFile: false,
            );
            await _player.seek(
              Duration(milliseconds: target.offsetMs),
              index: target.fileIndex,
            );
          }
        } catch (e, stack) {
          debugPrint('AudiobookController.seekSaved: $e\n$stack');
          debugPrint('[fushi-audiobook] seek to saved $savedMs ms failed: $e');
        }
      }

      // 先应用持久化速度再启动跟踪：播放速度由 just_audio 的内部状态持有，
      // 不走 notifyListeners 也能在下次 setSpeed / UI 读 `speed` getter 时反映。
      if ((initialSpeed - 1.0).abs() > 0.001) {
        try {
          await _player.setSpeed(initialSpeed);
        } catch (e, stack) {
          debugPrint('AudiobookController.setSpeed: $e\n$stack');
          debugPrint(
            '[fushi-audiobook] initial setSpeed $initialSpeed failed: $e',
          );
        }
      }

      // 恢复持久化音量（默认 1.0 不必下发；非默认才设，避免无谓 platform 调用）。
      // 与 speed/delay 同：load 不触发 persist 回调，载入不是用户操作。
      if ((initialVolume - 1.0).abs() > 0.001) {
        try {
          await _player.setVolume(initialVolume.clamp(0.0, 2.0));
        } catch (e, stack) {
          debugPrint('AudiobookController.setVolume: $e\n$stack');
          debugPrint(
            '[fushi-audiobook] initial setVolume $initialVolume failed: $e',
          );
        }
      }

      // 并发的下一轮 load 开头已替本轮补完过门，这里不能二次 complete。
      if (!ready.isCompleted) ready.complete();
      _startPositionTracking();
      notifyListeners();
    } finally {
      if (!ready.isCompleted) ready.complete();
    }
  }

  // ── 进度持久化 ─────────────────────────────────────────────────────────────

  /// 上次写入时位置对应的**整秒下标**（对齐上游 SasayakiPlayer.tick 的
  /// `Int(seconds.rounded(.down)) != lastUpdate` 语义：只要秒变了就存）。
  /// -1 表示从未保存过。
  int _lastSavedWholeSec = -1;

  /// 播放位置写入回调。调用方在 attach 时装入，一般实现为写 Drift database
  /// preferences。返回写库 Future，让 [flushPosition] 能 await 到真正落库
  /// （周期路径仍 fire-and-forget，不 await）。
  Future<void> Function(String bookKey, int positionMs)? onPositionWrite;

  Future<void> _enqueuePositionWrite(String uid, int posMs) {
    final Future<void> Function(String bookKey, int positionMs)? write =
        onPositionWrite;
    if (write == null) return _positionWriteTail;

    final Future<void> operation = _positionWriteTail.then<void>(
      (_) => write(uid, posMs),
    );
    // 尾链必须自行恢复，某一次写失败不能让所有后续 flush 永久短路；调用方仍拿到
    // 原始 operation，因此显式 flush/stop 可以观察并上抛本次错误。
    _positionWriteTail = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return operation;
  }

  /// 把当前播放位置写入持久化存储。对齐上游：**每整秒变化一次**就写。
  /// 125ms tick 触发 8 次里只有 1 次真的落库，IO 成本和上游等价。
  ///
  /// 调用时机：cue 变化（_updateCurrentCue）、暂停、dispose。
  ///
  /// 三条落库路径（本方法 / [flushPosition] / [stopPlayback]）采的都是 [globalPosition]
  /// 全书毫秒（BUG-2330）：多文件书若存文件内毫秒而不存文件下标，重开只能落回文件 0。
  void _maybeSavePosition({bool force = false}) {
    if (_stopRequested) return;
    final String? uid = _audiobook?.bookKey;
    if (uid == null) return;
    final int posMs = globalPosition.inMilliseconds;
    final int wholeSec = posMs ~/ 1000;
    if (!force && wholeSec == _lastSavedWholeSec) {
      return;
    }
    _lastSavedWholeSec = wholeSec;
    unawaited(
      _enqueuePositionWrite(uid, posMs).catchError((
        Object error,
        StackTrace stack,
      ) {
        debugPrint(
          '[AudiobookPlayerController] periodic position write failed: '
          '$error\n$stack',
        );
      }),
    );
  }

  /// 强制把当前播放位置同步写入持久层并 **await 到落库**。
  ///
  /// 用于 app 退到后台（reader 页 `didChangeAppLifecycleState` 的
  /// paused/inactive）：后台之后进程随时可能被系统杀掉，而硬杀场景 [dispose]
  /// 的 `force` 保存不会执行，周期保存（[_maybeSavePosition]）又是
  /// fire-and-forget（写库 Future 没人等，可能在进程被回收前还没 commit），
  /// 加上后台 Dart timer 挂起后周期保存本身也停了。这里在仍存活的 onPause
  /// 窗口里把当前位置 await 写穿，保证退到后台那一刻的进度可靠落库。
  Future<void> flushPosition() async {
    final String? uid = _audiobook?.bookKey;
    if (uid == null) {
      await _positionWriteTail;
      return;
    }
    final int posMs = globalPosition.inMilliseconds;
    _lastSavedWholeSec = posMs ~/ 1000;
    await _enqueuePositionWrite(uid, posMs);
  }

  /// 切换章节后更新当前章节的 cue 列表。
  ///
  /// 调用后控制器会继续播放（若已在播放），高亮随之跳转到新章节的 cue。
  /// 立即基于当前播放位置解析 currentCue，避免播放栏/高亮在 positionStream
  /// 下一次 tick 之前出现空白（尤其是暂停状态下 positionStream 不发事件）。
  void setChapterCues(List<AudioCue> cues) => _coord.setChapterCues(cues);

  void setAllBookCues(List<AudioCue> cues) {
    _coord.setAllBookCues(cues);
    _rebuildFileDurations();
  }

  /// cue 的 [AudioCue.endMs] 被就地更新后（TTS 朗读：一句合成完才知道真实时长）
  /// 重算各文件时长与全书时间轴。cue 对象身份不变，阅读器 / 歌词持有的引用照常有效。
  void refreshCueTimings() {
    _rebuildFileDurations();
    notifyListeners();
  }

  /// 从全书 cue 推算每个文件时长 = 该文件内 cue 的最大 endMs。推算口径只有
  /// [audiobookFileDurationsFromCues] 一份：持久化的全书毫秒按它编码，换字幕时
  /// 仓库层按同一口径换算进度（BUG-3197），两处口径漂开就会错位。
  void _rebuildFileDurations() {
    // 流式书没有字幕时推不出文件时长：用服务器给的音轨时长，整本进度条才走得动。
    // 规则只在 [audiobookPositionDurationsMs] 写一次，仓库层换字幕时用同一条换算。
    _fileDurationsMs = _positionDurationsFor(_coord.allBookCues);
    _sectionFirstCueCache.clear();
  }

  List<int> _positionDurationsFor(Iterable<AudioCue> cues) =>
      audiobookPositionDurationsMs(
        cues,
        remoteTrackDurationsMs:
            _remotePlayback?.trackDurationsMs ?? const <int>[],
      );

  // ── 播放控制 API ───────────────────────────────────────────────────────────

  /// 开始播放。
  ///
  /// 等待 just_audio 的平台 play 请求被接受。调用者仍可 fire-and-forget 本方法。
  ///
  /// ⚠️ **[stopPlayback] 绝不能等这个 Future settle**（BUG-1736）：just_audio 的
  /// 原生 Darwin(AVQueuePlayer) 与 Android(ExoPlayer) 后端把 play 的平台回调**挂起
  /// 到 pause / complete / stop 才触发**，于是「stop 等 play、而唯一能解开 play 的
  /// 正是 stop 自己」构成循环等待死锁，音频一路播到整本结束且无法手动关闭。
  /// 停止路径现在是同步采样位置 → stop → 落库，不再 await 任何激活 Future；
  /// BUG-1240 要求的「落库值取自 stop 归零之前」由同步采样满足。
  /// 这段文档此前写的正好相反，是当初把死锁写进来的直接来源，别再改回去。
  Future<void> play() async {
    // 对齐 Sasayaki：首次 play 之后才允许跨章自动翻页。打开书 / 恢复
    // 位置阶段 cue 与 reader 当前章不一致是常态，不应在用户没按播放时
    // 就把 reader 拉到音频章。
    _coord.onPlayRequested();
    // 用户在图片自动暂停窗口内手动播放：取消待恢复计时器并把视口从插图拉回当前
    // cue（否则计时器到点见已在播放而跳过 snap，视口卡在插图上直到下次 cue 推进）。
    // 手动按播放是显式“继续听书”手势，仍 snap；只复位 BUG-890 的窗口内翻页标志。
    // TODO-2389：跨章停留在「已 pause、定时器未武装」的窗口里只有 Completer 没有
    // Timer，用 isImagePaused 覆盖两种在途形态，并成对作废。
    if (isImagePaused) {
      _invalidateImageChapterPause();
      _readerMovedDuringImagePause = false;
      snapReaderToAudio();
    }
    await _activateMainPlayer();
    // BUG-3430：开书落在阅读存档，有声书位置在按播放这一刻接管（对齐 Hoshi 的
    // togglePlayback → displayCue(reveal)）。当前句往往没变（暂停在句 X、重开后按播放
    // 仍是句 X），不主动投影就要等下一句才翻过去；门控同跟读本身（跟随开、正在播）。
    resyncReaderToAudio();
  }

  Future<void> _activateMainPlayer() {
    if (_stopRequested) return Future<void>.value();
    // BUG-4349：已有一次激活在途、且它还没发出 play（必然会起播）或播放器正在播，
    // 这次请求已经被满足——并入它，不排到它后面。排到后面的话，它要等那次激活收尾
    // （= 下一次暂停）才执行，把那次暂停立刻顶回播放。
    final Future<void>? outstanding = _outstandingActivation;
    if (outstanding != null &&
        (!_outstandingActivationIssued || _player.playing)) {
      return outstanding;
    }
    late final Future<void> operation;
    operation = _playActivationTail.then<void>((_) async {
      // BUG-3430：开书慢时（Windows 尤甚）用户按播放可能早于「恢复上次播放位置」的
      // seek 落定；此刻起播，播放器先从 0 报位置，当前句跳到全书第一句再跳回。等载入
      // （含恢复 seek）完成再起播，与 [seekMs] 同一道门；从未载入时它本就已完成。
      await _loadReady.future;
      if (_stopRequested) return;
      _coord.armActivationRestore(
        platformIdleWithSource:
            _player.processingState == ProcessingState.idle &&
            _player.audioSource != null,
      );
      if (identical(_outstandingActivation, operation)) {
        _outstandingActivationIssued = true;
      }
      await playActivationSettled(_player.play(), _player.playingStream);
    });
    _outstandingActivation = operation;
    _outstandingActivationIssued = false;
    void settle() {
      if (identical(_outstandingActivation, operation)) {
        _outstandingActivation = null;
        _outstandingActivationIssued = false;
      }
    }

    _playActivationTail = operation.then<void>(
      (_) => settle(),
      onError: (Object _, StackTrace __) => settle(),
    );
    return operation;
  }

  /// 播放位置的唯一读口（文件下标 + 文件内毫秒，含首次激活落点的瞬态修正）。
  ({int fileIndex, int positionMs}) get _effectiveFilePosition =>
      _coord.effectivePosition;

  Future<void> pause() async {
    // TODO-2389：用户在插图停留期按暂停——成对作废，让 awaitImageChapterPause
    // 的 await 立刻返回（且续体因 epoch 不匹配不会把播放又恢复回去）。
    _invalidateImageChapterPause();
    _readerMovedDuringImagePause = false;
    _resumeMainAfterClip = false;
    // 用户自己暂停：不再算「停在屏末等续播」，翻屏只挪音频位置不起播。
    _coord.onUserPause();
    await _player.pause();
    _maybeSavePosition(force: true);
  }

  Future<void> togglePlayPause() async {
    _coord.cancelCueOnce();
    if (_player.playing) {
      await pause();
    } else {
      await play();
    }
  }

  /// 跳转到全局毫秒位置。
  ///
  /// 如果音频 duration 尚未就绪（null / 0）或目标超出范围，直接忽略，
  /// 避免 just_audio 将位置重置到 0。
  Future<void> seekMs(
    int positionMs, {
    JumpSource jumpSource = JumpSource.progressBar,
  }) async {
    await _loadReady.future;
    _reportAudioJump(
      _globalBaseOfFile(_player.currentIndex ?? 0) + positionMs,
      jumpSource,
    );
    await _seekWithinFile(positionMs);
  }

  /// [seekMs] 的本体，不报 [onBeforeAudioJump]：[seekGlobalMs] 已在入口报过、
  /// [seekRelative] 是步进不是跳转。
  Future<void> _seekWithinFile(int positionMs) async {
    await _loadReady.future;
    // 手动 seek（拖进度条 / 快进快退）是取代任何在途显式 seek 的新意图：放在 duration
    // 守卫之前，物理 seek 下不下发不影响「离开旧目标」（BUG-903）。
    _coord.onManualSeek();
    final Duration? dur = _player.duration;
    if (dur == null || dur.inMilliseconds <= 0) return;
    final int clampedMs = positionMs.clamp(0, dur.inMilliseconds);
    // BUG-3496：首次激活的落点没落定时用户拖了进度。
    _coord.retargetActivationRestore(clampedMs);
    await _player.seek(Duration(milliseconds: clampedMs));
    notifyListeners();
  }

  /// Restore a source locator on the original per-file media timeline.
  /// Unlike cue navigation this never applies the subtitle delay or clamps
  /// against the currently playing file's duration. Cue-derived durations are
  /// estimates, so only the target audio source's decoded duration is trusted.
  Future<void> restoreToFileOffset({
    required int fileIndex,
    required int positionMs,
  }) async {
    await _loadReady.future;
    if (fileIndex < 0 || fileIndex >= _audioFiles.length) {
      throw RangeError.range(fileIndex, 0, _audioFiles.length - 1, 'fileIndex');
    }
    if (positionMs < 0) {
      throw RangeError.value(positionMs, 'positionMs', 'Must be non-negative');
    }
    final List<IndexedAudioSource>? sequence = _player.sequence;
    final Duration? targetDuration =
        sequence != null && fileIndex < sequence.length
        ? sequence[fileIndex].duration
        : null;
    if (targetDuration != null &&
        targetDuration.inMilliseconds > 0 &&
        positionMs > targetDuration.inMilliseconds) {
      throw RangeError.range(
        positionMs,
        0,
        targetDuration.inMilliseconds,
        'positionMs',
      );
    }
    // BUG-3798：不清跨章守卫——它属于 reader 侧在飞的导航（见 [skipToCue]）。
    _coord.onSourceRepositioned();
    _coord.beginExplicitSeek(fileIndex, positionMs);
    try {
      await _seekPlatformForExplicitSeek(fileIndex, positionMs);
    } catch (_) {
      _coord.explicitSeekFailed(fileIndex, positionMs);
      rethrow;
    }
    notifyListeners();
  }

  /// 换掉整列流式音频源（TTS 朗读播放中换声音）：cue / 时间轴 / 会话不变，只把
  /// 每句的音频源换成新声音的源，落到第 [fileIndex] 句句首；[play] 为真时随即续播。
  ///
  /// 必须整列重设而不是只 seek：just_audio 已经向旧源要过、预读过的音频（当前句与
  /// 下一句）留在播放器里，不换源就会先播完旧声音。数量必须与现有文件列表一致。
  Future<void> replaceStreamSources({
    required List<File> audioFiles,
    required List<AudioSource> audioSources,
    required int fileIndex,
    required bool play,
  }) async {
    await _loadReady.future;
    // 换声音途中会话被停掉（[AudiobookSession.stop] 先立 `_stopRequested` 再
    // dispose）：不再碰已停 / 将释放的播放器，也不在 dispose 之后 notifyListeners。
    if (_stopRequested) return;
    if (audioSources.length != audioFiles.length ||
        audioFiles.length != _audioFiles.length) {
      throw ArgumentError.value(
        audioSources.length,
        'audioSources',
        'Must match the loaded files',
      );
    }
    if (fileIndex < 0 || fileIndex >= audioFiles.length) {
      throw RangeError.range(fileIndex, 0, audioFiles.length - 1, 'fileIndex');
    }
    // 只停播放器、不走 [pause]：换源不是用户暂停，不落位置、不作废插图停留。
    await _player.pause();
    _audioFiles = audioFiles;
    // BUG-3798：不清跨章守卫——它属于 reader 侧在飞的导航（见 [skipToCue]）。
    _coord.onSourceRepositioned();
    _coord.beginExplicitSeek(fileIndex, 0);
    try {
      await _awaitPlatformForExplicitSeek<Duration?>(
        () => _player
            .setAudioSource(
              concatenateAudiobookSources(audioSources),
              initialIndex: fileIndex,
              initialPosition: Duration.zero,
              preload: false,
            )
            .timeout(const Duration(seconds: 60)),
      );
    } catch (_) {
      _coord.explicitSeekFailed(fileIndex, 0);
      rethrow;
    }
    if (_stopRequested) return;
    notifyListeners();
    if (play) await this.play();
  }

  /// 快进 / 快退（秒）。
  Future<void> seekRelative(int deltaSeconds) async {
    final int newMs = (position.inMilliseconds + deltaSeconds * 1000).clamp(
      0,
      duration.inMilliseconds,
    );
    await _seekWithinFile(newMs);
  }

  /// 下发显式 seek 并登记「平台尚未返回」窗口
  /// （[AudiobookPlaybackCoordinator.platformSeekIssued]）。
  Future<void> _seekPlatformForExplicitSeek(int fileIndex, int positionMs) =>
      _awaitPlatformForExplicitSeek<void>(
        () =>
            _player.seek(Duration(milliseconds: positionMs), index: fileIndex),
      );

  /// 显式 seek 的平台操作（seek / 整列换源）一律经这里：窗口期间产生的位置都是
  /// 操作之前的，不能作为「已到位」的证据；抛错同样关窗。
  Future<T> _awaitPlatformForExplicitSeek<T>(Future<T> Function() op) async {
    final int id = _coord.platformSeekIssued();
    try {
      return await op();
    } finally {
      _coord.platformSeekReturned(id);
    }
  }

  /// BUG-3798：「跳章 + 定音频」组合操作（有声书面板「章节」tab）的第一步：在接下来
  /// 那次 [skipToCue] 发出前一律不发自动跨章。
  void holdCrossChapterUntilCallerSeek() =>
      _coord.holdCrossChapterUntilCallerSeek();

  /// 跳转到指定 cue 的起始位置（所有显式句子跳转的唯一漏斗）。
  ///
  /// [callerPositionsReader]：调用方自己负责把 reader 导航到这一句所在章（有声书面板
  /// 「章节」tab：先 seek 音频、再手动跳章）。此时本次 seek 不得再替它发一次自动跨章，
  /// 目标句登记为手动导航护栏（[UserHoldsReaderOnCue]），音频播到下一句才恢复跟随。
  ///
  /// [revealReader]：这是用户的**显式句子导航**（上一句 / 下一句 / 跨章跳句），暂停中
  /// 也要让 reader 视口跟到目标句（必要时翻页 / 跨章），见
  /// [consumeExplicitNavigationReveal]。按位置 / 收藏 / 书签 / 跳章定位音频的调用方
  /// 不传：它们要么自己定位 reader，要么本就不该在暂停时拽视口。
  ///
  /// [jumpSource]：构成大跨度跳转时报给 [onBeforeAudioJump] 的来源（默认点句；
  /// 章节定位 / 收藏 / 遥控等调用方显式传）。
  Future<void> skipToCue(
    AudioCue cue, {
    bool callerPositionsReader = false,
    bool revealReader = false,
    JumpSource jumpSource = JumpSource.cue,
  }) async {
    _coord.beginSkipToCue(cue, callerPositionsReader: callerPositionsReader);
    await _loadReady.future;
    final ({int audioFileIndex, int positionMs})? mappedPosition =
        _positionForCue(cue);
    if (mappedPosition == null) {
      // Invalid alignment data should fail closed; falling back to 0 makes
      // tap-to-seek look like it jumped to the start of the audiobook.
      return;
    }
    final int positionMs = _clampToKnownDuration(mappedPosition.positionMs);
    _reportAudioJump(
      _globalBaseOfFile(mappedPosition.audioFileIndex) + positionMs,
      jumpSource,
    );
    // BUG-1080：目标已成功定位、跳转必然发生 → 通知 reader 抬统计字数水位到目标
    // cue（跳过的段落不算已读）。放在物理 seek 之前。
    onExplicitCueJump?.call(cue);
    _coord.beginExplicitSeek(
      mappedPosition.audioFileIndex,
      positionMs,
      targetCue: cue,
    );
    await _seekPlatformForExplicitSeek(
      mappedPosition.audioFileIndex,
      positionMs,
    );
    _coord.landSkipToCue(
      cue,
      revealReader: revealReader,
      callerPositionsReader: callerPositionsReader,
    );
  }

  /// 播放指定 cue 单句后暂停，完成后回到之前的播放位置。
  ///
  /// 对齐 Hoshi `playCue(cue, stop: true)`：从 cue.startMs 播放到
  /// cue.endMs 自动暂停，恢复主播放器位置到调用前。
  Future<void> playCueOnce(AudioCue cue) async {
    await _loadReady.future;
    final ({int audioFileIndex, int positionMs})? startPosition =
        _positionForCue(cue);
    if (startPosition == null) return;

    // 停止点与起点同在音频时基：cue 在音频里真实结束于 endMs + delay。
    _coord.beginCueOnce(
      stopAtMs: _audioMsForCueMs(cue.endMs),
      returnTo: _effectiveFilePosition,
    );
    final int targetMs = _clampToKnownDuration(startPosition.positionMs);
    _coord.beginExplicitSeek(startPosition.audioFileIndex, targetMs);
    await _seekPlatformForExplicitSeek(startPosition.audioFileIndex, targetMs);
    // BUG-3798：单句试听同样不得放掉 reader 在飞跨章导航的守卫（见 [skipToCue]）。
    _coord.landCueOnce(cue);
    unawaited(_activateMainPlayer());
  }

  /// 从指定 cue 开始连续播放（不暂停）。
  ///
  /// 对齐 Hoshi `playCue(cue, stop: false)`：seek 到 cue.startMs
  /// 然后持续播放，不设 endMs 限制。
  Future<void> playCueAndContinue(AudioCue cue) async {
    _coord.cancelCueOnce();
    await skipToCue(cue);
    if (!_player.playing) {
      _coord.markPlayedOnce();
      unawaited(_activateMainPlayer());
    }
  }

  /// 跳到上一句（当前章节 cue 列表内）。
  ///
  /// 对齐上游 Sasayaki `prevCue()`：以 `currentCue?.startTime ?? currentPosition`
  /// 为参照 —— 当前 cue 存在就取它的前一条；落在 gap 里就取"最近一条起点早于
  /// 当前位置"的前一条。始终跳立即邻居，不做「播进本句一段时间先回句首」的
  /// 音乐播放器语义：长句播到中后段时那样会连按都回句首、到不了上一句
  /// （BUG-3791）。重播当前句走 [replayCurrentCue]。
  Future<void> skipToPrevCue() async {
    final List<AudioCue> cues = _coord.chapterCues;
    if (cues.isEmpty) return;
    final int? target = AudiobookCueIndex.prevCueIndex(
      cues: cues,
      currentCueIndex: _coord.currentCueIndex,
      currentCue: _coord.currentCue,
      audioFileIndex: _effectiveFilePosition.fileIndex,
      positionMs: _cueTimePositionMs,
    );
    if (target == null) {
      unawaited(onBoundarySkip?.call(-1));
      return;
    }
    await skipToCue(cues[target], revealReader: true);
  }

  /// 跳到下一句（当前章节 cue 列表内）。已在最后一句触发跨章边界跳句；未定位到 cue 时
  /// 按位置取下一句。
  Future<void> skipToNextCue() async {
    final List<AudioCue> cues = _coord.chapterCues;
    if (cues.isEmpty) return;
    final int? target = AudiobookCueIndex.nextCueIndex(
      cues: cues,
      currentCueIndex: _coord.currentCueIndex,
      audioFileIndex: _effectiveFilePosition.fileIndex,
      positionMs: _cueTimePositionMs,
    );
    if (target == null) {
      unawaited(onBoundarySkip?.call(1));
      return;
    }
    await skipToCue(cues[target], revealReader: true);
  }

  /// 重播当前句：回到当前句起点接着播（暂停中则开始播放）。「当前句」就是高亮的那句
  /// ——句间静音里是刚听完的那句。还没定位到任何句时按播放器位置解析。
  Future<void> replayCurrentCue() async {
    final List<AudioCue> cues = _coord.chapterCues;
    final int target = AudiobookCueIndex.replayCueIndex(
      cues: cues,
      currentCueIndex: _coord.currentCueIndex,
      audioFileIndex: _effectiveFilePosition.fileIndex,
      positionMs: _cueTimePositionMs,
    );
    if (target < 0) return;
    await playCueAndContinue(cues[target]);
  }

  /// 前跳或后跳 [delta] 句（正数前跳，负数后跳）。超出章节边界时 clamp 到首句 / 末句。
  Future<void> skipByCues(int delta) async {
    final List<AudioCue> cues = _coord.chapterCues;
    if (cues.isEmpty || delta == 0) return;
    int idx = _coord.currentCueIndex;
    if (idx < 0) {
      idx = AudiobookCueIndex.cueIndexAtFilePosition(
        cues: cues,
        audioFileIndex: _effectiveFilePosition.fileIndex,
        positionMs: _cueTimePositionMs,
      );
    }
    final int target = (idx + delta).clamp(0, cues.length - 1);
    if (target == idx) return;
    await skipToCue(cues[target], revealReader: true);
  }

  /// 跳转到指定 0-based cue 索引。
  Future<void> skipToCueIndex(int index) async {
    final List<AudioCue> cues = _coord.chapterCues;
    if (cues.isEmpty) return;
    final int clamped = index.clamp(0, cues.length - 1);
    await skipToCue(cues[clamped], revealReader: true);
  }

  /// 设置播放速度（例如 0.75 / 1.0 / 1.25 / 1.5）。
  /// 新值落 [onSpeedPersist]；相同值（容差 0.001）跳过写库但仍 setSpeed
  /// 一次以处理 just_audio 内部偶发丢速场景。
  Future<void> setSpeed(double speed) async {
    final double prev = _player.speed;
    await _player.setSpeed(speed);
    notifyListeners();
    if ((speed - prev).abs() < 0.001) return;
    final Future<void> Function(double)? persist = onSpeedPersist;
    if (persist != null) {
      unawaited(persist(speed));
    }
  }

  // ── 内部实现 ───────────────────────────────────────────────────────────────

  Future<void> _configureAudioSession() async {
    final AudioSession session = await AudioSession.instance;
    await session.configure(
      const AudioSessionConfiguration(
        avAudioSessionCategory: AVAudioSessionCategory.playback,
        avAudioSessionCategoryOptions: AVAudioSessionCategoryOptions.none,
        avAudioSessionMode: AVAudioSessionMode.spokenAudio,
        avAudioSessionRouteSharingPolicy:
            AVAudioSessionRouteSharingPolicy.defaultPolicy,
        avAudioSessionSetActiveOptions: AVAudioSessionSetActiveOptions.none,
        androidAudioAttributes: AndroidAudioAttributes(
          contentType: AndroidAudioContentType.music,
          usage: AndroidAudioUsage.media,
        ),
        androidWillPauseWhenDucked: false,
      ),
    );
    // HBK-AUDIT-069: load() 可被重复调用并重新进入此方法，必须先取消上一个
    // becomingNoisy 订阅，否则每次 re-load 都会泄漏一个仍会 _player.pause() 的
    // 监听器（对齐 audio_recorder_page 的 cancel-before-resubscribe 写法）。
    _noisySub?.cancel();
    _noisySub = session.becomingNoisyEventStream.listen((_) {
      _player.pause();
    });
  }

  void _startPositionTracking() {
    // 对齐 Sasayaki 的 CMTime(0.125) 周期观察者：just_audio 的 positionStream
    // 默认 200ms 间隔，改用 createPositionStream 锁到 125ms，让 cue 切换
    // 和高亮跟随更贴近 Sasayaki 的节奏。min == max 是固定周期（避免
    // 状态变化时 just_audio 自发降频到 maxPeriod）。
    _positionSub = _player
        .createPositionStream(
          minPeriod: _positionPollPeriod,
          maxPeriod: _positionPollPeriod,
        )
        .listen((pos) {
          _coord.tick(pos.inMilliseconds);
        });
    // 订阅播放状态流：just_audio 内部状态翻转（包括焦点丢失、播完自动暂停）
    // 都会在这里得到通知，UI 即时刷新播放/暂停图标。
    _playingSub = _player.playingStream.listen((_) {
      notifyListeners();
    });
    ProcessingState lastProcessingState = _player.processingState;
    _playbackErrorSub = _player.playbackEventStream.listen(
      (PlaybackEvent event) {
        // 播放**进入**终态（整本播完）：Android 端这次 seek 的回执永远不来（见
        // [ExplicitSeekPending.platformOp]），而终态的位置就是平台的真实位置。只认进入
        // 那一刻：已在终态时再发 seek，just_audio 的乐观事件仍带着旧的 completed，
        // 不能拿它关掉新 seek 的窗口。
        final ProcessingState previous = lastProcessingState;
        lastProcessingState = event.processingState;
        if (event.processingState == ProcessingState.completed &&
            previous != ProcessingState.completed) {
          _coord.abandonUnansweredSeek();
        }
      },
      onError: (Object e, StackTrace stack) {
        ErrorLogService.instance.log(
          'AudiobookController.playbackEvent',
          'playing=${_player.playing} '
              'state=${_player.processingState.name} '
              'index=${_player.currentIndex} '
              'pos=${_player.position.inMilliseconds}ms: $e',
          stack,
        );
        // 播放出错：平台不会再回这次 seek（Android `onPlayerError` 不回 seekResult，
        // 还会自行跳到下一个文件开头），目标已不可能按原样到达。
        _coord.abandonUnansweredSeek();
      },
    );
  }

  /// 被动跟随时高亮是否把 cue 滚进视口（对齐 Sasayaki `displayCue(cue, reveal:
  /// autoScroll && hasPlayedOnce)`）：跟随开、按过播放、正在播、非单句试听；文字领读
  /// 时只在「音频不在显示的这一屏」时为真。显式跳句的那一次 reveal 另走
  /// [consumeExplicitNavigationReveal]。reader 的 `_onCueChanged` 读一次。
  bool get shouldRevealCurrentCue => _coord.shouldRevealCurrentCue;

  /// 诊断用：暴露「按过播放」供 reader 日志打印，不参与业务判断。
  bool get hasPlayedOnce => _coord.hasPlayedOnce;

  /// 返回当前章 cue 中解码成 Sasayaki 且 sectionIndex 匹配给定值的
  /// cue 列表。对齐 Sasayaki 原版 reader.js 的 `applySasayakiCues(cues)`：
  /// ttu 切章时，reader 调用这个把"当前挂载段"的所有 cue 一次性批量传给
  /// WebView，JS 侧提前包好 `<span>` 存进 cueId→spans Map，之后每句高亮
  /// 只要 O(1) Map 查表，不再每次 TreeWalker 扫归一化字符。
  ///
  /// Sasayaki 路径一本书只有一个音频"章"（cue 列表扁平），所以当前章 cue
  /// 实际就是全书 cue。这里按 `SasayakiMatchCodec` 解码过滤出目标段，
  /// 不命中 / SMIL/JSON 路径的 cue 自然被跳过。
  List<AudioCue> sentenceAudioCuesForSection(int sectionIndex) {
    final List<AudioCue> out = <AudioCue>[];
    for (final AudioCue cue in _coord.chapterCues) {
      final SubtitleRematchFragment? frag = SubtitleRematchCodec.tryDecode(
        cue.textFragmentId,
      );
      if (frag == null) continue;
      if (frag.sectionIndex != sectionIndex) continue;
      out.add(cue);
    }
    return out;
  }

  /// 由 reader 在章节跳转完成（或失败）后调用：放跨章守卫，用当前播放位置重算 cue 并
  /// 立刻 notify。无论成功失败都必须调用，否则守卫永远卡住。
  void notifySectionRestoreCompleted({
    required int currentReaderSection,
    required bool success,
  }) => _coord.notifySectionRestoreCompleted(success: success);

  /// 用户手动翻章时放掉跨章守卫，防止旧跨章逻辑卡死。
  void cancelChapterTransition() => _coord.cancelChapterTransition();

  /// BUG-2529：reader 的跨章导航中止（装载抛错 / 等待超时）时解除守卫——那条落地回执
  /// 永远不会来。图片章停留序列在途时不放序列的守卫。
  void abortChapterTransition() => _coord.abortChapterTransition();

  /// reader 的目录 / 链接 / 搜索 / 书签 / 翻页跳转：手动选的章保持可见，直到音频换到
  /// 别的句或用户要求重新跟随。
  void noteManualReaderNavigation() {
    // BUG-890：图片等待自动暂停窗口内的手动翻页 → 用户已离开插图那句，到点恢复时不
    // 强制 snap 回音频位（见 [triggerImagePause]）。
    if (isImagePaused) {
      _readerMovedDuringImagePause = true;
    }
    _coord.noteManualReaderNavigation();
  }

  /// 正文面脱开（歌词模式在场）：正文停在进歌词那一刻，不跟随音频翻页 / 换章；
  /// 「跟随音频」开关此时只管歌词列表。不持久化、不改 [followAudio]。
  bool get readerDetached => _coord.readerDetached;

  /// 进入 / 退出歌词模式时由 reader 调用。
  void setReaderDetached(bool value) => _coord.setReaderDetached(value);

  // ── 文字领读 ───────────────────────────────────────────────────────────────

  bool get textLeads => _coord.textLeads;

  /// 音频是被「播到屏末」停下、正等用户翻屏续播。
  bool get pausedAtPageEnd => _coord.pausedAtPageEnd;

  /// reader 写入「选了文字领读 && VN 模式」。是否真正生效还要看跟随开关与歌词模式。
  void setTextLeadsRequested(bool value) => _coord.setTextLeadsRequested(value);

  /// reader 每次换屏（以及同屏重建）上报当前屏的句子范围；[bounds] 为 null = 本屏
  /// 没有句子（插图屏）或解析不到。音频怎么跟由状态机的翻屏决策决定。
  ///
  /// [adoptOnly]：只登记范围、不做翻屏决策（[onTextLeadsActivated] 那次补报）。
  Future<void> onReaderPageBounds(
    TextLeadsPageBounds? bounds, {
    bool adoptOnly = false,
  }) async {
    final TextLeadsPageDecision? decision = _coord.onReaderPageBounds(
      bounds,
      adoptOnly: adoptOnly,
    );
    if (decision == null || bounds == null) return;
    switch (decision.action) {
      case TextLeadsPageAction.none:
        return;
      case TextLeadsPageAction.resumeHere:
        await _activateMainPlayer();
      case TextLeadsPageAction.seekToPageStart:
        // 屏已经在用户手里定好了：本次 seek 不得再替它翻页 / 跨章。
        await skipToCue(bounds.first, callerPositionsReader: true);
        if (decision.play && !_player.playing) {
          _coord.markPlayedOnce();
          await _activateMainPlayer();
        }
    }
  }

  /// 翻转 Follow audio 开关并经 [onFollowAudioPersist] 落库。相同值调用不 notify
  /// 也不写库。OFF → ON 时主动把正文拉回当前句（跨章请跳章，同章带强制 reveal）。
  void setFollowAudio(bool value) {
    if (followAudio.value == value) return;
    followAudio.value = value;
    final Future<void> Function(bool)? persist = onFollowAudioPersist;
    if (persist != null) {
      unawaited(persist(value));
    }
    _coord.onFollowAudioChanged(value);
  }

  /// 把 reader 当前页强制对齐到音频所在页（OFF → ON 翻跟随 / 插图停留结束 / 手动
  /// 播放打断插图停留）。已在跨章 await 中幂等返回。
  void snapReaderToAudio() => _coord.snapReaderToAudio();

  /// 把 reader 视口按「跟随音频」意图重新投影到当前 cue（回前台 / 跨章重锚落定后），
  /// 不改播放状态；只在被动跟随本就会 reveal 时生效，并尊重手动翻页（BUG-2961）。
  void resyncReaderToAudio() => _coord.resyncReaderToAudio();

  // HBK-AUDIT-070: snapAudioToReader / getReaderViewportPos 是从未被装配的死
  // 伪功能——没有任何生产者给 getReaderViewportPos 赋值，也没有调用方调用
  // snapAudioToReader；且唯一可能的视口生产者 AudiobookBridge.getViewportNormOffset
  // 输出的是 0..10000 进度分数而非 cue 的 normChar 偏移，坐标空间不兼容。
  // 在出现真实生产者前删除该半成品，避免误导维护者。

  /// 设置音画延迟（毫秒），带边界夹取。对齐上游 Sasayaki sheet 的 ±2s
  /// slider 范围；超出这个范围几乎不可能是有意义的对齐偏移。
  /// 写库走 [onDelayPersist]。相同值跳过 notify/写库。
  void setDelayMs(int ms) {
    final int clamped = ms.clamp(-600000, 600000);
    if (delayMs.value == clamped) return;
    delayMs.value = clamped;
    // 立刻在当前位置重查 cue，让高亮即时反映新偏移，不用等
    // positionStream 下一 tick（暂停状态下完全不发）。
    _coord.tick(_player.position.inMilliseconds);
    final Future<void> Function(int)? persist = onDelayPersist;
    if (persist != null) {
      unawaited(persist(clamped));
    }
  }

  /// 将 cue 映射到 just_audio playlist index + 文件内毫秒（音频时基，已含音画
  /// 偏移：cue 在音频里真实出现于 `startMs + delayMs`，与 tick 侧
  /// `effectiveMs = pos - delayMs` 互为逆变换）。
  ({int audioFileIndex, int positionMs})? _positionForCue(AudioCue cue) {
    final int? positionMs = AudiobookCueIndex.positionMsForCue(
      audioFileIndex: cue.audioFileIndex,
      startMs: cue.startMs,
      audioFileCount: _audioFiles.length,
      delayMs: delayMs.value,
    );
    if (positionMs == null) return null;
    return (audioFileIndex: cue.audioFileIndex, positionMs: positionMs);
  }

  /// cue 时基的毫秒 → 音频时基（加音画偏移，下界 0）。
  int _audioMsForCueMs(int cueMs) =>
      AudiobookCueIndex.cueMsToAudioMs(cueMs: cueMs, delayMs: delayMs.value);

  /// 当前播放位置换算到 cue 时基（减音画偏移，下界 0），供按位置查句的导航用。
  int get _cueTimePositionMs =>
      (position.inMilliseconds - delayMs.value).clamp(0, 1 << 30);

  int _clampToKnownDuration(int positionMs) {
    final Duration? dur = _player.duration;
    if (dur == null || dur.inMilliseconds <= 0) return positionMs;
    return positionMs.clamp(0, dur.inMilliseconds);
  }

  /// 测试钩子：直接以指定位置驱动一次位置 tick，模拟 positionStream 的一帧（含显式
  /// seek 加载期的瞬态位置）。生产代码不调用。
  @visibleForTesting
  void debugUpdateCueForPosition(int posMs) => _coord.tick(posMs);

  // ── 生命周期 ───────────────────────────────────────────────────────────────

  /// 真正停播（止声）：先把主播放器仍持有的当前位置写穿，再停掉主播放器与
  /// clip 播放器并释放其 native 解码器。供退出/停止会话路径在 [dispose] 之前 `await`。
  ///
  /// 根因（BUG-278 / TODO-367）：会话停止路径 [AudiobookSession.stop] 此前是
  /// `await controller.pause(); controller.dispose();`。`pause()`（just_audio
  /// 语义「保留解码器以便快速恢复」）**不释放 native 资源**，紧随的
  /// `dispose()` 在 `ChangeNotifier` 同步签名里是 fire-and-forget（无法 await
  /// 异步的平台拆除），二者竞争——Android(ExoPlayer) 上表现为退出/停止后音频仍在响。
  ///
  /// `stop()`（just_audio 语义「app 暂时不再播音频，释放解码器与 native 资源」）
  /// 才是真正「让声音停下并放掉资源」的操作，与 [load] 第一步、[stopClip] 的
  /// 「先 stop 再 dispose」一致。把它做成可 `await`：先 stop settle 完平台切换，
  /// 再让调用方 dispose，避免「stop 的异步平台切换」与「dispose 置 `_disposed`」
  /// 交错触发 just_audio 内部状态机崩溃。`_clipPlayer` 同理。
  Future<void> stopPlayback() {
    final Future<void>? existing = _stopPlaybackFuture;
    if (existing != null) return existing;
    // 同步立 fence，挡住 stop 调用后同一 event-loop 内到来的新 play/tick。
    _stopRequested = true;
    return _stopPlaybackFuture = _stopPlaybackOnce();
  }

  Future<void> _stopPlaybackOnce() async {
    // TODO-2389：退出阅读器是 reader 级作废（`_stopRequested` 已同步立起，续体
    // 即便被唤醒也不得恢复播放）。
    _invalidateReaderTransition();
    _resumeMainAfterClip = false;
    // stop 之后平台不会再回在途的显式 seek（Android 只在 READY / 下一次 seek 回执），
    // 窗口在这里关，不留给 dispose；屏末停播状态一并作废。
    _coord.onStopped();
    final AudioPlayer? clip = _clipPlayer;
    _finishClipPlayback(RangePlaybackEnd.interrupted);

    Object? firstError;
    StackTrace? firstStack;
    void remember(Object error, StackTrace stack) {
      firstError ??= error;
      firstStack ??= stack;
    }

    // BUG-1240 的不变式是「落库的位置必须是 stop 归零**之前**的位置」。位置采样
    // （`_player.position`）是**同步**的，所以在这里取值就已经满足该不变式，不需要
    // ——也绝不能——先 await 任何在途 Future。
    //
    // 尤其不能 `await _playActivationTail`：那会与下面的 `_player.stop()` 形成循环
    // 等待（后端差异与后果见 [_playActivationTail] 的文档）。顺序因此定为
    // 「同步采样 → 发出落库写 → 先止声 → 再 await 落库」：stop 反过来成为解开在途
    // play 的那一方，且音频停得更快（不被一次数据库写入挡在前面）。
    final String? uid = _audiobook?.bookKey;
    final int? sampledPosMs = uid == null
        ? null
        : globalPosition.inMilliseconds;

    // 位置写必须在 `_player.stop()` **之前发出**（这里只建链，不 await），真正的
    // await 放到 stop 之后 —— 两个位置都不能挪：
    //   * 在 stop 之前 **发出**：写的是 stop 归零前采样到的值（BUG-1240），且不让
    //     一次数据库写挡在止声前面。
    //   * 在 stop 之后 **await**：保证本方法返回时落库已完成。
    //   * 但**绝不能把 `_enqueuePositionWrite` 的调用本身挪到 stop 之后**。
    //     `_enqueuePositionWrite` 是往 `_positionWriteTail` 上 `.then()` 接链；在
    //     `_player.stop()` 之后才接链会挂死 —— `now_listening_mini_bar_exit_flash_test`
    //     的三条用例会各自吃满 10 分钟超时（该测试用 `tester.runAsync` 在真实异步区
    //     跑 stop，而尾链此前是在 widget 测试的 FakeAsync 时钟下建立的；stop 之后再
    //     往上接，新链就永远等不到那个不会被推进的时钟）。这条是实测结论，别凭
    //     「反正最后都要 await」把两者合并回一处。
    Future<void>? pendingWrite;
    _stopSampledGlobalMs = sampledPosMs;
    if (uid != null && sampledPosMs != null) {
      _lastSavedWholeSec = sampledPosMs ~/ 1000;
      pendingWrite = _enqueuePositionWrite(uid, sampledPosMs);
    }

    // 即使持久层失败，也必须尽力停掉两个播放器；错误在资源收束后再抛。
    try {
      final Future<void> Function()? stopForTesting =
          debugStopMainPlayerForTesting;
      await (stopForTesting?.call() ?? _player.stop());
    } catch (error, stack) {
      remember(error, stack);
    }
    if (clip != null) {
      try {
        await clip.stop();
      } catch (error, stack) {
        remember(error, stack);
      }
    }

    try {
      await (pendingWrite ?? _positionWriteTail);
    } catch (error, stack) {
      remember(error, stack);
    }

    final Object? error = firstError;
    if (error != null) {
      Error.throwWithStackTrace(error, firstStack!);
    }
  }

  /// [stopPlayback] 同步采样到的全书毫秒（按采样那一刻手里的 cue 编码）；
  /// 未 stop 过为 null。供 [reencodeStoppedPositionForCues] 换编码用。
  int? _stopSampledGlobalMs;

  /// BUG-3197：会话期间字幕被整组替换（库里的 cue 已是新的、仓库层也已把存着的
  /// 进度换成新编码）时，[stopPlayback] 按控制器手里的**旧 cue** 落的那次位置是
  /// 旧编码。这里在 stop 之后把控制器的 cue 换成 [cues]，并把 stop 采样的位置按
  /// 新 cue 重新编码再落一次——真实时间位置（文件下标 + 文件内偏移）不变。
  ///
  /// 为什么不在 stop **之前**换 cue：那要先 await 一次读库，[stopPlayback] 的同步
  /// 采样 / 止声 fence / 位置写接链就都被推到一个异步缺口之后（见
  /// [_stopPlaybackOnce] 里「绝不能把 `_enqueuePositionWrite` 挪到 stop 之后」那段
  /// 实测结论）。两份 cue 推出的文件时长相同（没换字幕 / 只改文本）时是空操作。
  Future<void> reencodeStoppedPositionForCues(List<AudioCue> cues) async {
    final List<int> previous = _fileDurationsMs;
    final List<int> next = _positionDurationsFor(cues);
    if (listEquals(previous, next)) return;
    setAllBookCues(cues);
    final String? uid = _audiobook?.bookKey;
    final int? sampled = _stopSampledGlobalMs;
    if (uid == null || sampled == null) return;
    final int rebased = rebaseAudiobookGlobalPositionMs(
      sampled,
      previous,
      next,
    );
    _stopSampledGlobalMs = rebased;
    _lastSavedWholeSec = rebased ~/ 1000;
    await _enqueuePositionWrite(uid, rebased);
  }

  /// 会话期间库里的全书 cue 被整组替换（书架 / 互联「只更新字幕」重新导入字幕，
  /// BUG-3251）：改用新 cue，使之后的周期位置写入立即按新 cue 推出的文件时长编码。
  /// 播放器本身的（文件, 偏移）不动；仓库层已在同一事务里把库里的进度换成新编码。
  /// 两份 cue 推出的文件时长相同时什么都不做（返回 false）——那种替换不影响编码，
  /// 也就不去打扰阅读器按章节灌的 cue。
  bool adoptReplacedBookCues(List<AudioCue> cues) {
    if (cues.isEmpty) return false;
    if (listEquals(_fileDurationsMs, _positionDurationsFor(cues))) {
      return false;
    }
    setAllBookCues(cues);
    return true;
  }

  /// 测试钩子：主播放器是否处于播放态（just_audio 公开状态）。
  @visibleForTesting
  bool get debugMainPlayerPlaying => _player.playing;

  @override
  void dispose() {
    _coord.onDisposed();
    _pageStopTimer?.cancel();
    _pageStopTimer = null;
    _teardownForDispose();
    // 同步 dispose 无法 await stop（会与 just_audio 异步平台切换竞争），止声职责
    // 交给停止路径（[AudiobookSession.stop] → [stopPlayback]）在 dispose 前完成；
    // 这里只做 just_audio 自身的资源释放。fire-and-forget（同步签名无法 await）——
    // 进程退出等不关心文件句柄何时真正放掉的路径用这条。
    _clipPlayer?.dispose();
    _clipPlayer = null;
    _player.dispose();
    _displayCueSignal.dispose();
    super.dispose();
  }

  /// 可 await 的释放（TODO-1212）：先 `await` 掉底层 [AudioPlayer.dispose]（这一步才
  /// 真正释放 native/libmpv 音频文件句柄），再走 [dispose] 同样的同步清理。
  ///
  /// 根因：[dispose] 里 `_player.dispose()` 是 fire-and-forget（`void dispose()`
  /// 同步签名丢弃了 Future），返回给调用方时底层文件句柄仍在异步释放中。数据根迁移
  /// （桌面「数据存储位置」）要在停音频后立即 rename 数据根子树，此时句柄未放 →
  /// Windows 同盘 rename 撞「文件被占用」硬失败。本方法把释放做成可等待，
  /// [AudiobookSession.stop] 改调它，确保 stop 返回时音频文件句柄**真已放掉**。
  ///
  /// 与 [dispose] 二选一调用（都会 `super.dispose()`，不得对同一实例都调）。
  Future<void> disposeAndRelease() async {
    Object? firstError;
    StackTrace? firstStack;
    try {
      await stopPlayback();
    } catch (error, stack) {
      firstError = error;
      firstStack = stack;
    }
    _teardownForDispose();
    // 先 await clip / 主播放器的底层释放——句柄真放掉再返回（迁移 rename 前提）。
    try {
      await _clipPlayer?.dispose();
    } catch (error, stack) {
      firstError ??= error;
      firstStack ??= stack;
    }
    _clipPlayer = null;
    try {
      await _player.dispose();
    } catch (error, stack) {
      firstError ??= error;
      firstStack ??= stack;
    } finally {
      super.dispose();
    }
    final Object? error = firstError;
    if (error != null) {
      Error.throwWithStackTrace(error, firstStack!);
    }
  }

  /// [dispose] 与 [disposeAndRelease] 共用的同步清理（取消订阅/定时器、dispose
  /// 各 notifier、force-flush 位置）；不含底层播放器释放（两条路径对它处理不同：
  /// 同步 fire-and-forget vs 可 await 释放）。
  void _teardownForDispose() {
    if (_teardownDone) return;
    _teardownDone = true;
    // stopPlayback 已写穿最终 live position；stop 后再 force-save 会把归零值覆盖回去。
    if (!_stopRequested) {
      _maybeSavePosition(force: true);
    }
    // TODO-2389：销毁是 reader 级作废；只 cancel Timer 会让在途
    // awaitImageChapterPause 永久挂起（且它的续体绝不能在 dispose 后 notify）。
    _invalidateReaderTransition();
    _coord.abandonUnansweredSeek();
    _positionSub?.cancel();
    _playingSub?.cancel();
    _playbackErrorSub?.cancel();
    _noisySub?.cancel();
    followAudio.dispose();
    delayMs.dispose();
    imagePauseSec.dispose();
    _clipStateSub?.cancel();
    _clipStateSub = null;
    _clipPositionSub?.cancel();
    _clipPositionSub = null;
    _finishClipPlayback(RangePlaybackEnd.interrupted);
  }

  /// 用临时片段播放器只放 [range] 这一段。返回 null = 区间无效、没起播；否则返回这段的
  /// [RangePlayback]：片段播到终点以 [RangePlaybackEnd.reachedEnd] 完成，被 [stopClip] /
  /// 下一次 [playRange] / [stopPlayback] / 销毁收掉以 [RangePlaybackEnd.interrupted] 完成。
  ///
  /// 注意本方法 `await clip.play()`，而 just_audio 的 `play()` 要到播完 / 暂停 / 停止才
  /// 返回——所以调用方拿到句柄时它多半已经结束；调用方的状态一律跟句柄走，不要拿「本
  /// 方法返回了」当「开始播了」。
  Future<RangePlayback?> playRange(AudioPlaybackRange range) async {
    if (range.audioFileIndex < 0 ||
        range.audioFileIndex >= _audioFiles.length) {
      return null;
    }
    if (range.endMs <= range.startMs) {
      return null;
    }
    final bool shouldResumeMain = _resumeMainAfterClip || _player.playing;
    await stopClip(resumeMain: false);

    _resumeMainAfterClip = shouldResumeMain;
    if (_player.playing) {
      await _player.pause();
    }

    final AudioPlayer clip = AudioPlayer();
    _clipPlayer = clip;
    final RangePlayback playback = RangePlayback();
    _clipPlayback = playback;

    final AudiobookRemotePlayback? remote = _remotePlayback;
    if (remote == null) {
      await clip.setAudioSource(
        ClippingAudioSource(
          child: AudioSource.file(_audioFiles[range.audioFileIndex].path),
          start: Duration(milliseconds: range.startMs),
          end: Duration(milliseconds: range.endMs),
        ),
      );
    } else {
      // 流式源不能交给 ClippingAudioSource（它只认 UriAudioSource）：整轨装进临时播放
      // 器，seek 到句首，再盯着位置在句尾停下。
      await clip.setAudioSource(remote.buildTrackSource(range.audioFileIndex));
      await clip.seek(Duration(milliseconds: range.startMs));
    }
    await clip.setSpeed(_player.speed);

    _clipStateSub?.cancel();
    _clipStateSub = clip.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed) {
        stopClip(reason: RangePlaybackEnd.reachedEnd);
      }
    });
    _clipPositionSub?.cancel();
    _clipPositionSub = null;
    if (remote != null) {
      final Duration end = Duration(milliseconds: range.endMs);
      _clipPositionSub = clip.positionStream.listen((Duration position) {
        if (position >= end) stopClip(reason: RangePlaybackEnd.reachedEnd);
      });
    }

    await clip.play();
    return playback;
  }

  /// 停掉 [playRange] 起的片段；[reason] 是交给调用方句柄的结局（片段自己播到终点时
  /// 由监听方传 [RangePlaybackEnd.reachedEnd]，其余一律算打断）。
  Future<void> stopClip({
    bool resumeMain = true,
    RangePlaybackEnd reason = RangePlaybackEnd.interrupted,
  }) async {
    _finishClipPlayback(reason);
    _clipStateSub?.cancel();
    _clipStateSub = null;
    _clipPositionSub?.cancel();
    _clipPositionSub = null;
    final AudioPlayer? old = _clipPlayer;
    if (old != null) {
      _clipPlayer = null;
      await old.stop();
      old.dispose();
    }
    if (resumeMain && _resumeMainAfterClip) {
      _resumeMainAfterClip = false;
      unawaited(_activateMainPlayer());
    }
  }

  /// [playRange] 句柄的唯一收尾点。
  void _finishClipPlayback(RangePlaybackEnd reason) {
    final RangePlayback? playback = _clipPlayback;
    _clipPlayback = null;
    playback?.finish(reason);
  }
}

/// 协调状态机读的平台 / 会话事实，现读控制器的 just_audio 播放器与 reader 回调。
final class _ControllerPlayerFacts implements AudiobookPlayerFacts {
  _ControllerPlayerFacts(this._c);

  final AudiobookPlayerController _c;

  @override
  bool get playing => _c._player.playing;

  @override
  int get fileIndex => _c._player.currentIndex ?? 0;

  @override
  int get positionMs => _c._player.position.inMilliseconds;

  @override
  bool get platformLoading =>
      _c._player.processingState == ProcessingState.loading;

  @override
  int? get durationMs => _c._player.duration?.inMilliseconds;

  @override
  double get speed => _c._player.speed;

  @override
  int get delayMs => _c.delayMs.value;

  @override
  bool get followAudio => _c.followAudio.value;

  @override
  int get readerSection => _c.getCurrentReaderSection?.call() ?? -1;
}

/// [AudiobookPlayerController.displayCueChanged] 的发信器（[ChangeNotifier] 的
/// notify 是 protected，包一层只露一个 [fire]）。
class _DisplayCueSignal extends ChangeNotifier {
  void fire() => notifyListeners();
}
