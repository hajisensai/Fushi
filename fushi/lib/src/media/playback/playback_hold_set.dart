/// 「临时按住播放」的唯一记账处，媒体无关：视频、音乐、有声书、漫画朗读共用。
///
/// 会临时暂停播放的功能（查词浮层、副屏查词、字级选词光标、进后台、编辑对话框……）
/// 各是一个 [PlaybackHoldReason]。入口调 [PlaybackHoldSet.acquire]，出口调
/// [PlaybackHoldSet.release]；「要不要替用户续播」只在这里判一次：
///
/// - 只有本集合暂停过正在播的媒体，才欠一次续播（[PlaybackHoldSet.resumeOwed]）；
///   按住之前本来就停着的，全部放手后也不播。
/// - 还有别的持有者**按着**时不续播，最后一个按着的放手才续。只登记、没要求暂停的
///   持有者（`acquire(pause: false)`：对应的「查词时暂停」设置关着）不算按着，不挡
///   别人的续播。
/// - 用户期间自己接管了播放（[PlaybackHoldSet.surrender]，或构造时给了 `playback`
///   后观察到的「停 → 播」）就不再欠，之后放手不替用户播起来。
/// - 媒体已自然播完（[PlaybackHoldTarget.isAtNaturalEnd]）不续播。
///
/// 新增一个暂停来源：加一个 [PlaybackHoldReason] 值，入口 acquire、出口 release。
/// 不要在页面里另记「是不是我停的」布尔量，也不要写「别人是否还按着」的组合判定
/// （`playback_hold_set_guard_test.dart` 会红）。
///
/// 自动连播、遥控命令不是「按住」，不经本类。
library;

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';

import 'package:fushi/src/media/playback/starts_playback.dart';

/// 谁在按住播放。
enum PlaybackHoldReason {
  /// 页内查词浮层（整条浮层栈算一个持有者，栈全关才放手）。
  lookup,

  /// 第二块屏的伴侣查词页上为本页打开的查词。
  companionLookup,

  /// 字级选词光标会话。
  caret,

  /// 全屏字幕浏览器（从开始拉起到收起）。
  subtitleBrowser,

  /// 应用进后台。
  background,

  /// 编辑类对话框（打字时别往前播）、借走播放头的试听对话框。
  dialog,

  /// 手机遥控在本机上开的查词（互联遥控页点字幕行）。
  remoteLookup,

  /// 系统音频打断（来电、别的 app 抢走音频焦点）。系统表示可以恢复的打断结束时
  /// `release(resume: true)`；系统没说能恢复的打断不欠续播。与查词等同在一份集合里：
  /// 打断结束时查词还按着就不续播，最后一个放手的才续。
  audioInterruption,

  /// 桌面歌词上点词开的查词（音乐）。
  desktopLyricsLookup,

  /// 有声书悬浮字幕上点词开的查词（查词卡在阅读器之外：桌面全局查词卡 / 主窗常驻
  /// 查词宿主 / Android 独立进程的查词窗）。记在控制器的主播放器按住账里，不依赖
  /// 阅读器在不在场。
  floatingLyricLookup,

  /// 有声书插图停留：遇到插图停几秒让用户看图，到点（或阅读器变不可见）放手。
  illustrationStay,

  /// 有声书单句试听：临时片段播放器借走出声，试听收场放手。
  clipPreview,
}

/// 能被按住的播放。各媒体各写一个薄适配。
abstract interface class PlaybackHoldTarget {
  /// 此刻在播（或正在为出声做准备）。
  bool get isPlaying;

  /// 媒体已自然播完：此时续播等于从头重播，不替用户做。
  bool get isAtNaturalEnd;

  /// 暂停。不等它生效（暂停是副作用，不能卡住弹窗）。
  void pause();

  /// 续上被按住的播放（不是用户显式的「播放」）。
  ///
  /// 带 `@startsPlayback`：全仓「替用户续播」只有 [PlaybackHoldSet.release] 调它这一
  /// 处（`fushi_playback_play_sites` 账本登记）；各媒体的实现覆写它，经别处直接调实现
  /// 也按这个 kind 计数。
  @startsPlayback
  void resume();
}

/// 用几个闭包拼出来的 [PlaybackHoldTarget]（页面里现成的播放器 / 引擎）。
class CallbackPlaybackHoldTarget implements PlaybackHoldTarget {
  CallbackPlaybackHoldTarget({
    required bool Function() isPlaying,
    required void Function() pause,
    required void Function() resume,
    bool Function()? isAtNaturalEnd,
  }) : _isPlaying = isPlaying,
       _pause = pause,
       _resume = resume,
       _isAtNaturalEnd = isAtNaturalEnd;

  final bool Function() _isPlaying;
  final void Function() _pause;
  final void Function() _resume;
  final bool Function()? _isAtNaturalEnd;

  @override
  bool get isPlaying => _isPlaying();

  @override
  bool get isAtNaturalEnd => _isAtNaturalEnd?.call() ?? false;

  @override
  void pause() => _pause();

  @override
  void resume() => _resume();
}

class PlaybackHoldSet {
  /// [playback] 非空时监听它：按住期间看到「停 → 播」的跳变就当作用户接管
  /// （等价于 [surrender]）。本集合自己的续播先清账再起播，不会被算进去。
  ///
  /// [stopBorrowed]：播放头可能被临时借去放别的（视频制卡试听）的媒体传它——正借着就
  /// 停下那段借用的播放并返回 true。借用期间出的声不是「正在播的媒体」，[acquire] 停下它
  /// 但不欠续播。
  PlaybackHoldSet(
    this._target, {
    Listenable? playback,
    bool Function()? stopBorrowed,
  }) : _playback = playback,
       _stopBorrowed = stopBorrowed {
    if (playback != null) {
      _wasPlaying = _target.isPlaying;
      playback.addListener(_onPlaybackChanged);
    }
  }

  final PlaybackHoldTarget _target;
  final Listenable? _playback;
  final bool Function()? _stopBorrowed;
  final Set<PlaybackHoldReason> _held = <PlaybackHoldReason>{};

  /// [_held] 里只登记、没要求暂停的那些（见 [acquire] 的 `pause`）。
  final Set<PlaybackHoldReason> _passive = <PlaybackHoldReason>{};
  bool _resumeOwed = false;
  bool _wasPlaying = false;

  /// 有人按着。
  bool get isHeld => _held.isNotEmpty;

  /// [reason] 按着。
  bool holds(PlaybackHoldReason reason) => _held.contains(reason);

  /// 还按着的来源。
  Set<PlaybackHoldReason> get reasons =>
      Set<PlaybackHoldReason>.unmodifiable(_held);

  /// 全部放手后要不要续播：本集合暂停过正在播的媒体，且用户期间没有接管。
  bool get resumeOwed => _resumeOwed;

  /// [reason] 开始按住。幂等（同一来源每层弹窗 / 每个新查词都可以再调）。
  ///
  /// [pause] 为 false 时只登记持有、不碰播放（「查词时暂停」设置关着），也不挡别的
  /// 持有者续播。此刻在播就暂停并记一次欠的续播；本来停着就不动。返回这次调用有
  /// 没有暂停播放。
  ///
  /// [pause] 必填（BUG-5934）：原先默认 true，视频页、网页视频页、手机遥控查词都
  /// 没传「查词时暂停」，开关关着也照停。查词类来源传各自的设置；进后台、编辑对话框、
  /// 选词光标这类本就必须停的来源明写 `pause: true`。
  bool acquire(PlaybackHoldReason reason, {required bool pause}) {
    if (pause) {
      _passive.remove(reason);
    } else if (!_held.contains(reason)) {
      _passive.add(reason);
    }
    _held.add(reason);
    if (!pause) return false;
    // 借用播放头的那段（试听）停下就完了：媒体本来在不在播已由借用前那次按住记过账。
    if (_stopBorrowed?.call() ?? false) return false;
    if (!_target.isPlaying) return false;
    _resumeOwed = true;
    _target.pause();
    return true;
  }

  /// [reason] 放手。还有别的持有者按着就什么都不做；最后一个按着的放手时结账：欠着续播、
  /// [resume] 为 true、媒体没播完才续播。[resume] 为 false 只销账、保持暂停
  /// （副屏被拔走这类「无人操作」的放手）。返回这次调用有没有续播。
  bool release(PlaybackHoldReason reason, {bool resume = true}) {
    _held.remove(reason);
    _passive.remove(reason);
    if (_held.length > _passive.length) return false;
    final bool owed = _resumeOwed;
    _resumeOwed = false;
    if (!owed || !resume || _target.isAtNaturalEnd) return false;
    _target.resume();
    return true;
  }

  /// 有一个续播意图，但它不是用户显式的「播放」（有声书文字领读翻屏续播这类替用户
  /// 起播）：还有持有者**按着**就把它记成一笔欠的续播，等最后一个按着的放手时由
  /// [release] 续上，返回 true；没人按着返回 false，调用方自己起播。只登记、没要求
  /// 暂停的持有者（`acquire(pause: false)`）不算按着。
  bool deferResumeWhileHeld() {
    if (_held.length <= _passive.length) return false;
    _resumeOwed = true;
    return true;
  }

  /// 用户接管了播放（按住期间自己播 / 停，或选了「制卡后不续播」）：销账，持有者
  /// 照旧按着，但之后放手不再续播。
  void surrender() {
    _resumeOwed = false;
  }

  /// 换了媒体 / 音源：全部持有连同欠账一起作废，不续播。
  void clear() {
    _held.clear();
    _passive.clear();
    _resumeOwed = false;
  }

  void _onPlaybackChanged() {
    final bool playing = _target.isPlaying;
    if (playing && !_wasPlaying) _resumeOwed = false;
    _wasPlaying = playing;
  }

  void dispose() {
    _playback?.removeListener(_onPlaybackChanged);
  }
}

/// 系统音频打断事件记进 [holds]（音乐会话与视频后台会话共用这一条映射）：
///
/// - 压低音量（导航播报等）由系统降音量，不暂停；
/// - 暂时性打断（来电等，[AudioInterruptionType.pause]）：按住，结束时系统表示可以
///   恢复才续播——仍有别的持有者按着就等它放手；
/// - 系统没说能恢复的打断：暂停但不欠续播。
void applyAudioInterruption(
  PlaybackHoldSet holds,
  AudioInterruptionEvent event,
) {
  if (event.begin) {
    switch (event.type) {
      case AudioInterruptionType.duck:
        return;
      case AudioInterruptionType.pause:
        holds.acquire(PlaybackHoldReason.audioInterruption, pause: true);
      case AudioInterruptionType.unknown:
        if (holds.acquire(PlaybackHoldReason.audioInterruption, pause: true)) {
          holds.surrender();
        }
    }
    return;
  }
  if (!holds.holds(PlaybackHoldReason.audioInterruption)) return;
  holds.release(
    PlaybackHoldReason.audioInterruption,
    resume: event.type == AudioInterruptionType.pause,
  );
}
